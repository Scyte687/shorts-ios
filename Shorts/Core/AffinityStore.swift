import Foundation

/// Aprendizaje LOCAL de gustos (v0.1.9): afinidad por canal de
/// YouTube y por tema, guardada SOLO en el dispositivo
/// (UserDefaults). Ningún servidor se entera: las señales nacen
/// de lo que Enrique hace en la app (me gusta, guardar, cuánto
/// ve, qué salta) y alimentan dos cosas: la mezcla del
/// «Siguiendo» y el reorden del «Para ti», ambos en
/// `YouTubeShortsSource`. Instagram NO registra señales ni usa
/// esta afinidad: su fuente queda intacta.
///
/// Modelo:
/// - Cada canal y cada tema guarda un valor crudo en
///   [-10, +10] y la fecha de su última señal.
/// - **Decaimiento**: al LEER, el valor se multiplica por
///   0,5^(días desde la última señal / 14) — vida media de
///   ~14 días: lo reciente pesa más y lo viejo se apaga solo.
/// - Sin datos = neutro (0).
/// - **Puntuación combinada** de un vídeo = afinidad de su
///   canal + afinidad de sus temas, con la parte de temas
///   acotada a ±5 para que un título cargado de palabras no
///   eclipse al canal.
///
/// Pesos de las señales (los aplica `ShortsFeedModel`, solo
/// para la fuente YouTube):
/// - «Me gusta»: +2 (quitarlo: −1, la mitad).
/// - Guardar / «Ver más tarde»: +1,5 (quitarlo: −0,75).
/// - Ver ≥90 %: +1. Bucle completo extra: +0,5.
/// - Salto rápido (<2 s o <25 % visto): −1.
/// - Visionado parcial intermedio: 0.
///
/// Semilla desde Instagram (v0.1.9): el `puntaje` de la lista
/// propia de canales (historial real de Instagram: likes×3 +
/// guardados×2 + seguido×1, rango 12–475 en el archivo fuente)
/// se normaliza a esta escala con
/// `0,5 + 8,5 × (puntaje − 12) / (475 − 12)` acotado a
/// [0,5, 9]: el canal más querido de su historial arranca en
/// +9 (afinidad alta) y el menor en +0,5 (neutro positivo).
/// La semilla se guarda APARTE de las puntuaciones vivas, se
/// aplica una sola vez y `reset()` vuelve a ella (sin semilla,
/// a cero). Los temas NO se siembran: la exportación de
/// Instagram no trae textos, solo autor y enlace.
final class AffinityStore {
    static let shared = AffinityStore()

    enum Tier {
        case high, neutral, low, veryLow
    }

    private struct Entry: Codable {
        var value: Double
        var updatedAt: TimeInterval
    }

    private static let channelsKey = "affinity.channels.v1"
    private static let topicsKey = "affinity.topics.v1"
    private static let seedKey = "affinity.seed.v1"
    private static let seedAppliedKey = "affinity.seedApplied.v1"
    private static let halfLifeDays = 14.0
    private static let range = 10.0
    /// Tope de la contribución de los temas a la combinada.
    static let topicContributionCap = 5.0

    private let lock = NSLock()
    private var channels: [String: Entry]
    private var topics: [String: Entry]
    private var seed: [String: Double]

    private init() {
        channels = Self.load(Self.channelsKey)
        topics = Self.load(Self.topicsKey)
        seed = UserDefaults.standard.dictionary(forKey: Self.seedKey) as? [String: Double] ?? [:]
    }

    // MARK: - Persistencia

    private static func load(_ key: String) -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return [:] }
        return decoded
    }

    private func persistChannels() {
        if let data = try? JSONEncoder().encode(channels) {
            UserDefaults.standard.set(data, forKey: Self.channelsKey)
        }
    }

    private func persistTopics() {
        if let data = try? JSONEncoder().encode(topics) {
            UserDefaults.standard.set(data, forKey: Self.topicsKey)
        }
    }

    // MARK: - Lectura (con decaimiento)

    private func decayed(_ entry: Entry?, now: Date) -> Double {
        guard let entry else { return 0 }
        let ageDays = max(0, now.timeIntervalSince1970 - entry.updatedAt) / 86_400
        let factor = pow(0.5, ageDays / Self.halfLifeDays)
        return min(Self.range, max(-Self.range, entry.value * factor))
    }

    /// Afinidad efectiva (con decaimiento) de un canal; 0 si
    /// no hay datos o el id viene vacío.
    func score(channelID: String?) -> Double {
        guard let channelID, !channelID.isEmpty else { return 0 }
        lock.lock(); defer { lock.unlock() }
        return decayed(channels[channelID], now: Date())
    }

    /// Afinidad efectiva de un tema; 0 si no hay datos.
    func topicScore(_ topic: String) -> Double {
        lock.lock(); defer { lock.unlock() }
        return decayed(topics[topic], now: Date())
    }

    /// La parte de temas de la combinada: suma de las
    /// afinidades de los temas del vídeo, acotada a ±5.
    func topicsScore(_ topicsList: [String]) -> Double {
        let sum = topicsList.reduce(0.0) { $0 + topicScore($1) }
        return min(Self.topicContributionCap, max(-Self.topicContributionCap, sum))
    }

    /// Puntuación combinada de un vídeo: canal + temas acotados.
    func combinedScore(channelID: String?, topics topicsList: [String]) -> Double {
        score(channelID: channelID) + topicsScore(topicsList)
    }

    /// Clase de un canal por su afinidad efectiva: alta
    /// (≥ +3), neutra (−1…+3, o sin datos), baja (−4…−1) y
    /// muy baja (< −4). Modula frecuencia y rebanada en el
    /// «Siguiendo».
    func tier(channelID: String?) -> Tier {
        let value = score(channelID: channelID)
        if value >= 3 { return .high }
        if value <= -4 { return .veryLow }
        if value <= -1 { return .low }
        return .neutral
    }

    var hasSeed: Bool {
        lock.lock(); defer { lock.unlock() }
        return !seed.isEmpty
    }

    // MARK: - Señales

    /// Registra una señal: mueve el canal y TODOS los temas
    /// del vídeo con el mismo delta. El valor guardado es el
    /// efectivo (ya decaído) más el delta, acotado a ±10, con
    /// la fecha de ahora: el decaimiento vuelve a contar desde
    /// esta señal.
    func record(channelID: String?, topics topicsList: [String], delta: Double) {
        guard delta != 0 else { return }
        let now = Date()
        lock.lock(); defer { lock.unlock() }
        if let channelID, !channelID.isEmpty {
            let current = decayed(channels[channelID], now: now)
            channels[channelID] = Entry(
                value: min(Self.range, max(-Self.range, current + delta)),
                updatedAt: now.timeIntervalSince1970
            )
            persistChannels()
        }
        guard !topicsList.isEmpty else { return }
        for topic in topicsList {
            let current = decayed(topics[topic], now: now)
            topics[topic] = Entry(
                value: min(Self.range, max(-Self.range, current + delta)),
                updatedAt: now.timeIntervalSince1970
            )
        }
        persistTopics()
    }

    // MARK: - Semilla y restablecer

    /// La normalización del `puntaje` de la lista propia
    /// (12–475 en el archivo fuente) a la escala de afinidad:
    /// lineal a [0,5, 9] — positivo siempre (viene de su
    /// historial real de gustos) y con el máximo en afinidad
    /// alta, cerca del tope.
    static func normalizedSeed(puntaje: Double) -> Double {
        let t = min(1, max(0, (puntaje - 12) / (475 - 12)))
        return 0.5 + 8.5 * t
    }

    /// Aplica la semilla de canales (id → puntaje CRUDO de la
    /// lista). La semilla se guarda aparte SIEMPRE (es el
    /// punto al que vuelve `reset()`), pero solo se vuelca a
    /// las puntuaciones vivas LA PRIMERA VEZ: lo que el uso ya
    /// movió no se re-siembra en cada arranque.
    func applySeed(rawScores: [String: Double]) {
        guard !rawScores.isEmpty else { return }
        let normalized = rawScores.mapValues(Self.normalizedSeed)
        lock.lock(); defer { lock.unlock() }
        seed = normalized
        UserDefaults.standard.set(seed, forKey: Self.seedKey)
        guard !UserDefaults.standard.bool(forKey: Self.seedAppliedKey) else { return }
        let now = Date().timeIntervalSince1970
        for (channelID, value) in normalized where channels[channelID] == nil {
            channels[channelID] = Entry(value: value, updatedAt: now)
        }
        persistChannels()
        UserDefaults.standard.set(true, forKey: Self.seedAppliedKey)
    }

    /// «Restablecer aprendizaje»: las puntuaciones vivas
    /// vuelven a la SEMILLA (canales) y los temas a cero — la
    /// exportación de Instagram no trae temas que sembrar —.
    /// Sin semilla, todo vuelve a cero/neutro.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        channels = seed.mapValues { Entry(value: $0, updatedAt: now) }
        topics = [:]
        persistChannels()
        persistTopics()
    }
}

/// Extracción de temas de un short (v0.1.9): hashtags del
/// título y palabras significativas del título (más las
/// etiquetas que la fuente traiga, p. ej. los `tags` de
/// TubeHaus). Normalización: minúsculas y sin acentos; fuera
/// las palabras vacías ES/EN, los tokens de 1–2 letras y los
/// puramente numéricos. Máximo 8 temas por vídeo, sin repetir.
enum TopicExtractor {
    private static let stopwords: Set<String> = [
        // ES
        "con", "los", "las", "una", "uno", "unos", "unas", "del", "que",
        "por", "para", "como", "mas", "pero", "sus", "sin", "sobre",
        "tambien", "este", "esta", "esto", "estos", "estas", "ese",
        "esa", "eso", "cuando", "donde", "quien", "muy", "ya", "asi",
        "hay", "fue", "son", "era", "esto", "nos", "les", "mis", "tus",
        "shorts", "short", "video", "videos",
        // EN
        "the", "and", "for", "with", "this", "that", "from", "your",
        "you", "are", "was", "were", "have", "has", "not", "but",
        "all", "can", "her", "his", "its", "our", "out", "who",
        "how", "why", "what", "when", "new", "one", "two",
    ]

    static func topics(fromTitle title: String, keywords: [String] = []) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            let topic = normalize(raw)
            guard topic.count >= 3,
                  !topic.allSatisfy(\.isNumber),
                  !stopwords.contains(topic),
                  seen.insert(topic).inserted
            else { return }
            result.append(topic)
        }
        // Hashtags primero: son el tema declarado del vídeo.
        for token in title.split(whereSeparator: { $0.isWhitespace }) where token.hasPrefix("#") {
            add(String(token.dropFirst()))
        }
        for token in title.components(separatedBy: CharacterSet.alphanumerics.inverted) {
            add(token)
        }
        for keyword in keywords {
            for token in keyword.components(separatedBy: CharacterSet.alphanumerics.inverted) {
                add(token)
            }
        }
        return Array(result.prefix(8))
    }

    private static func normalize(_ raw: String) -> String {
        raw.lowercased()
            .folding(options: [.diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }
}
