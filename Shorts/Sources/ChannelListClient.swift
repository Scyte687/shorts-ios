import Foundation

/// La lista PROPIA de canales de la casa, servida como JSON
/// estático por el servidor (`shortsdata.myhosts.work`): el
/// cruce cuentas de Instagram → canales de YouTube que Enrique
/// sigue de verdad, ya puntuado y ordenado por el servidor
/// (puntaje descendente). Es la fuente de canales del
/// «Siguiendo» de YouTube desde v0.1.5: ver el porqué en el
/// comentario-documento de `followingPage` en
/// `YouTubeShortsSource`.
///
/// El archivo trae ~500 entradas con esta forma:
///
///     { "autor_ig": …, "puntaje": …, "likes": …, "guardados": …,
///       "seguido": …, "clase": "claro" | "dudoso" | "sin_canal",
///       "canal_youtube": { "nombre": …, "handle": …,
///                          "channel_id": …, "url": … } }
///
/// De todo eso a la app solo le importan dos cosas: la `clase`
/// y el `channel_id`. La decodificación es TOLERANTE a propósito:
/// en las entradas `sin_canal`, `canal_youtube` (o su
/// `channel_id`) viene nulo o ni siquiera aparece, y un JSON
/// que el servidor regenere con algún campo de menos no debe
/// tumbar la lista entera — cada entrada que no aporta un id
/// útil se salta, sin más.
///
/// Resolución (pensada para que el «Siguiendo» nunca dependa de
/// que este archivo esté vivo):
///
/// 1. Red primero: si responde 200 y la lista útil no es
///    vacía, se guarda en caché (UserDefaults) y se devuelve.
/// 2. Si la red falla, no responde 200 o la lista útil sale
///    vacía, se devuelve la caché si no está vacía.
/// 3. Si no hay caché, se devuelve nil y quien llama cae a su
///    respaldo (las suscripciones de sousvide).
///
/// Esta clase NO lanza: un fallo aquí jamás es un error de cara
/// al usuario, porque siempre hay caché o respaldo detrás.
final class ChannelListClient {

    /// La URL del archivo. El segmento largo es la llave de
    /// acceso del vhost (mismo patrón que el resto de servicios
    /// `*.myhosts.work` de la casa): sin él, el servidor no
    /// sirve el JSON.
    private static let listURL = URL(
        string: "https://shortsdata.myhosts.work/95db4d9ee9becba0/canales.json"
    )!

    /// Clave de la caché en UserDefaults, versionada: si el
    /// formato de lo guardado cambiara algún día, se sube la
    /// versión y la caché vieja se ignora sola.
    private static let cacheKey = "shortsdataChannelIDs.v1"

    private let urlSession: URLSession

    init() {
        let config = URLSessionConfiguration.default
        // Timeout razonable para un archivo estático pequeño:
        // si el servidor no responde en ~15 s, el «Siguiendo»
        // no puede esperar — mejor la caché o el respaldo.
        config.timeoutIntervalForRequest = 15
        self.urlSession = URLSession(configuration: config)
    }

    // MARK: - Formas del archivo

    /// Una entrada del JSON. Solo se decodifican los campos que
    /// la app usa (`clase` y `canal_youtube.channel_id`); el
    /// resto (`autor_ig`, `puntaje`, conteos…) lo ignora el
    /// decodificador. Todo opcional: la tolerancia manda.
    private struct Entry: Decodable {
        let clase: String?
        /// El puntaje del historial de Instagram (v0.1.9):
        /// likes×3 + guardados×2 + seguido×1, rango 12–475 en
        /// el archivo fuente. El JSON publicado SÍ lo trae (a
        /// nivel de entrada); alimenta la SEMILLA de afinidad
        /// de canales, no la lista de ids.
        let puntaje: Double?
        let canalYoutube: Canal?

        enum CodingKeys: String, CodingKey {
            case clase
            case puntaje
            case canalYoutube = "canal_youtube"
        }

        struct Canal: Decodable {
            let channelID: String?

            enum CodingKeys: String, CodingKey {
                case channelID = "channel_id"
            }
        }
    }

    // MARK: - Resolución

    /// Los `channel_id` útiles de la lista, EN EL ORDEN DEL
    /// ARCHIVO (puntaje descendente, como lo sirve el
    /// servidor), sin duplicados: los de las entradas con clase
    /// «claro» o «dudoso» cuyo id no venga vacío. Las entradas
    /// «sin_canal» no aportan nada por construcción.
    ///
    /// Devuelve nil SOLO cuando no hay red útil ni caché: es la
    /// señal para que quien llama use su respaldo.
    func resolveChannelIDs() async -> [String]? {
        if let fresh = await fetchChannelIDs(), !fresh.isEmpty {
            UserDefaults.standard.set(fresh, forKey: Self.cacheKey)
            return fresh
        }
        let cached = UserDefaults.standard.stringArray(forKey: Self.cacheKey) ?? []
        return cached.isEmpty ? nil : cached
    }

    /// La vuelta a la red. Cualquier problema (transporte, un
    /// estado que no sea 200, un cuerpo que no decodifique)
    /// devuelve nil en silencio: el error de cara al usuario,
    /// si lo hay, lo decide el respaldo de quien llama, nunca
    /// esta lista.
    private func fetchChannelIDs() async -> [String]? {
        var request = URLRequest(url: Self.listURL)
        // El archivo se regenera en el servidor; nada de servir
        // una copia vieja de la caché HTTP de URLSession cuando
        // se está pidiendo la fresca.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await urlSession.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return nil }
        return Self.usefulIDs(from: entries)
    }

    // MARK: - Semilla de afinidad (v0.1.9)

    private static let seedCacheKey = "shortsdataChannelSeed.v1"

    /// La semilla de afinidad de canales: id → `puntaje` crudo
    /// de su entrada en la lista (solo claro/dudoso con id y
    /// puntaje). Se resuelve con la misma disciplina que los
    /// ids (red → caché) y se vuelca a `AffinityStore`, que la
    /// normaliza, la guarda aparte y la aplica una sola vez.
    /// Si el JSON no trajera el campo, no hay semilla y el
    /// arranque es neutro, como estaba previsto.
    func resolveChannelSeed() async {
        if let fresh = await fetchChannelSeed(), !fresh.isEmpty {
            if let data = try? JSONEncoder().encode(fresh) {
                UserDefaults.standard.set(data, forKey: Self.seedCacheKey)
            }
            AffinityStore.shared.applySeed(rawScores: fresh)
            return
        }
        if let data = UserDefaults.standard.data(forKey: Self.seedCacheKey),
           let cached = try? JSONDecoder().decode([String: Double].self, from: data),
           !cached.isEmpty {
            AffinityStore.shared.applySeed(rawScores: cached)
        }
    }

    private func fetchChannelSeed() async -> [String: Double]? {
        var request = URLRequest(url: Self.listURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await urlSession.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return nil }
        var scores: [String: Double] = [:]
        for entry in entries {
            guard entry.clase == "claro" || entry.clase == "dudoso",
                  let puntaje = entry.puntaje,
                  let raw = entry.canalYoutube?.channelID
            else { continue }
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, scores[id] == nil else { continue }
            scores[id] = puntaje
        }
        return scores
    }

    /// El filtro de la lista: clase «claro»/«dudoso», id
    /// presente y no vacío (ni tras recortar espacios), orden
    /// del archivo y sin duplicados (el primero manda, que es
    /// el de mayor puntaje).
    private static func usefulIDs(from entries: [Entry]) -> [String] {
        var seen: Set<String> = []
        var ids: [String] = []
        for entry in entries {
            guard entry.clase == "claro" || entry.clase == "dudoso",
                  let raw = entry.canalYoutube?.channelID
            else { continue }
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            ids.append(id)
        }
        return ids
    }
}
