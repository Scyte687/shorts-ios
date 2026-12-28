import AVFoundation
import Combine
import Foundation

/// Pool de reproductores del pager: un AVPlayer por ítem en la
/// ventana (anterior, actual, siguiente), precarga de vecinos,
/// bucle al terminar (un short se repite, como en X/TikTok) y la
/// selección de audio ORIGINAL portada de sousvide 0.2.1: se lee el
/// manifiesto maestro del propio video, se saca el idioma de la
/// pista marcada `acont=original` y se selecciona por etiqueta de
/// idioma; sin manifiesto, manda la escalera de nombres.
///
/// Desde v0.1.1 la resolución es POR INTENTOS, como la escalera de
/// sousvide: cuando una URL falla al reproducir (estado `.failed`
/// o `FailedToPlayToEndTime`) el pool baja un peldaño pidiendo a
/// la fuente el intento siguiente en vez de condenar el ítem para
/// toda la sesión; solo tras agotar los intentos el ítem queda
/// marcado como fallido (y el botón Reintentar reinicia la
/// escalera desde el peldaño 0).
@MainActor
final class ShortsPlayerPool: ObservableObject {
    @Published private(set) var currentProgress: Double = 0
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var currentDuration: Double = 0
    @Published private(set) var currentIsPlaying = false
    /// Fotograma listo por ítem: la celda enseña la miniatura hasta
    /// que el reproductor del ítem actual puede sonar.
    @Published private(set) var readyIDs: Set<String> = []
    /// Toque sostenido a 2× en curso (ítem 9): la celda enseña la
    /// pastilla «2×» mientras dure.
    @Published private(set) var holdSpeedActive = false

    @Published var isMuted = false {
        didSet { for player in players.values { player.isMuted = isMuted } }
    }

    /// El detalle que la resolución aprende de paso (conteos y
    /// estado del espectador en YouTube): la vista lo vuelca al ítem.
    var onDetail: ((String, ShortDetail) -> Void)?

    /// Al cambiar de ítem: los segundos que el anterior estuvo
    /// sonando en primer plano (con los bucles sumados). La vista lo
    /// convierte en la señal de visionado de la fuente.
    var onViewingEnded: ((String, Double) -> Void)?

    private var watchedSeconds: [String: Double] = [:]

    private(set) var currentID: String?
    private var players: [String: AVPlayer] = [:]
    private var playerItems: [String: AVPlayerItem] = [:]
    private var resolving: Set<String> = []
    private var failedIDs: Set<String> = []
    /// Peldaño actual de la escalera por ítem y el contexto para
    /// poder re-pedir a la fuente sin que la vista intervenga.
    private var attempts: [String: Int] = [:]
    private var resolveContext: [String: (item: ShortItem, source: ShortSource)] = [:]
    /// Instalaciones que ya bajaron un peldaño por
    /// `FailedToPlayToEndTime` (el aviso puede repetirse).
    private var descendedInstalls: Set<ObjectIdentifier> = []
    /// Tras un toque sostenido a 2×, el toque simple que llega con
    /// la misma soltada se traga (sería la pausa que nadie pidió).
    private var suppressTapUntil: Date?
    private var manifestAudio: [String: ManifestAudio] = [:]
    /// La rendición más alta que ofrece el manifiesto maestro
    /// de cada ítem (v0.1.8), leída de sus `#EXT-X-STREAM-INF`
    /// en la MISMA lectura que elige el audio original.
    private var manifestTopResolution: [String: CGSize] = [:]
    /// Ítems cuya ruta pide forzar la calidad máxima (v0.1.8:
    /// el HLS de TubeHaus y el respaldo HLS de sousvide).
    private var forceMaximumQualityIDs: Set<String> = []
    /// Cabeceras HTTP del asset por ítem (v0.1.6: el Bearer de
    /// TubeHaus): viajan en las opciones del AVURLAsset y en la
    /// lectura del manifiesto para el audio original.
    private var playbackHeaders: [String: [String: String]] = [:]
    private var observations: [String: [NSKeyValueObservation]] = [:]
    private var timeObservers: [String: Any] = [:]
    private var notificationObservers: [String: [NSObjectProtocol]] = [:]

    private static let maxAttempts = 4

    private struct ManifestAudio {
        let originalLanguage: String?
        let dubbedLanguages: Set<String>
    }

    func player(for id: String) -> AVPlayer? { players[id] }
    func hasFailed(_ id: String) -> Bool { failedIDs.contains(id) }

    // MARK: - Ventana y reproducción

    /// Fija el ítem actual dentro de su lista: pausa todo lo demás,
    /// conserva solo la ventana ±1 y arranca (o sigue) el actual.
    func setCurrent(item: ShortItem, in items: [ShortItem], source: ShortSource) {
        if let previous = currentID, previous != item.id {
            let watched = watchedSeconds[previous] ?? 0
            watchedSeconds[previous] = 0
            if watched > 0 {
                onViewingEnded?(previous, watched)
            }
            clearHoldSpeed()
        }
        currentID = item.id
        currentProgress = 0
        currentTime = 0
        currentDuration = 0

        let window: Set<String>
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            let slice = items[max(0, index - 1)...min(items.count - 1, index + 1)]
            window = Set(slice.map(\.id))
        } else {
            window = [item.id]
        }
        evict(outside: window)

        for (id, player) in players where id != item.id {
            player.pause()
        }
        for neighbor in items where window.contains(neighbor.id) {
            ensureResolved(neighbor, source: source)
        }
        if let player = players[item.id], playerItems[item.id]?.status == .readyToPlay {
            player.play()
        }
    }

    func togglePlayPause() {
        guard let currentID, let player = players[currentID] else { return }
        if player.timeControlStatus == .paused {
            player.play()
        } else {
            clearHoldSpeed()
            player.pause()
        }
    }

    func pauseCurrent() {
        guard let currentID else { return }
        clearHoldSpeed()
        players[currentID]?.pause()
    }

    func playCurrent() {
        guard let currentID else { return }
        players[currentID]?.play()
    }

    func pauseAll() {
        clearHoldSpeed()
        for player in players.values { player.pause() }
    }

    /// Al pasar la app a segundo plano: el visionado del ítem
    /// actual se reporta AHORA (en v0.1.0 esa señal solo salía al
    /// cambiar de ítem, y el último short de cada sesión — y su
    /// entrada en el `seen` del servidor — se perdía siempre).
    func flushViewing() {
        guard let currentID else { return }
        let watched = watchedSeconds[currentID] ?? 0
        watchedSeconds[currentID] = 0
        if watched > 0 {
            onViewingEnded?(currentID, watched)
        }
    }

    private func evict(outside window: Set<String>) {
        for id in Array(players.keys) where !window.contains(id) {
            teardown(id: id)
            attempts[id] = nil
            resolveContext[id] = nil
        }
    }

    private func teardown(id: String) {
        players[id]?.pause()
        if let observer = timeObservers[id] {
            players[id]?.removeTimeObserver(observer)
        }
        timeObservers[id] = nil
        observations[id]?.forEach { $0.invalidate() }
        observations[id] = nil
        notificationObservers[id]?.forEach { NotificationCenter.default.removeObserver($0) }
        notificationObservers[id] = nil
        players[id] = nil
        playerItems[id] = nil
        readyIDs.remove(id)
        manifestAudio[id] = nil
        manifestTopResolution[id] = nil
        forceMaximumQualityIDs.remove(id)
        playbackHeaders[id] = nil
    }

    // MARK: - Resolución e instalación (escalera por intentos)

    private func ensureResolved(_ item: ShortItem, source: ShortSource) {
        guard players[item.id] == nil, !resolving.contains(item.id), !failedIDs.contains(item.id) else { return }
        resolveContext[item.id] = (item, source)
        resolving.insert(item.id)
        let attempt = attempts[item.id] ?? 0
        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await source.resolvePlayback(item, attempt: attempt)
                self.resolving.remove(item.id)
                if let detail = resolved.detail {
                    self.onDetail?(item.id, detail)
                }
                self.install(
                    id: item.id, url: resolved.url, headers: resolved.headers,
                    forceMaximumQuality: resolved.forceMaximumQuality
                )
            } catch {
                self.resolving.remove(item.id)
                if error.isCancellation { return }
                self.descendOrFail(id: item.id)
            }
        }
    }

    /// Un peldaño falló (resolviendo o ya sonando): baja al
    /// siguiente si la escalera tiene más; si no, el ítem queda
    /// fallido y la celda ofrece el reintento manual.
    private func descendOrFail(id: String) {
        guard let context = resolveContext[id] else {
            failedIDs.insert(id)
            return
        }
        let attempt = attempts[id] ?? 0
        guard attempt < Self.maxAttempts else {
            failedIDs.insert(id)
            return
        }
        attempts[id] = attempt + 1
        ensureResolved(context.item, source: context.source)
    }

    /// Reintento manual de un ítem fallido: la escalera entera
    /// vuelve a empezar desde el peldaño 0.
    func retry(_ item: ShortItem, source: ShortSource) {
        failedIDs.remove(item.id)
        attempts[item.id] = 0
        resolveContext[item.id] = (item, source)
        ensureResolved(item, source: source)
        if currentID == item.id, let player = players[item.id] {
            player.play()
        }
    }

    private func install(id: String, url: URL, headers: [String: String], forceMaximumQuality: Bool) {
        // Las cabeceras del asset (v0.1.6: el Bearer de
        // TubeHaus) viajan en las opciones del AVURLAsset:
        // AVPlayer las manda al pedir la lista y cada segmento.
        // La clave va como LITERAL: «AVURLAssetHTTPHeaderFieldsKey»
        // no es una constante pública del SDK (a diferencia de
        // sus hermanas de cookies/user-agent), AVFoundation la
        // reconoce solo por su nombre como cadena.
        let asset = headers.isEmpty
            ? AVURLAsset(url: url)
            : AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        playbackHeaders[id] = headers
        let playerItem = AVPlayerItem(asset: asset)
        if forceMaximumQuality {
            // v0.1.8 — calidad máxima FORZADA en las rutas HLS
            // de YouTube (TubeHaus y el respaldo HLS de
            // sousvide). Medido contra TubeHaus (Hermes, 5
            // shorts): cuando el 1080p H.264 SÍ está en el
            // maestro, AVPlayer por ABR solía quedarse por
            // debajo porque nadie le pedía el máximo. Aquí se
            // le pide: pico de bitrate SIN límite (0) y, en
            // cuanto la lectura del manifiesto (la misma que
            // elige el audio original) lo conoce, la resolución
            // máxima fijada a la rendición más alta que ese
            // maestro ofrece (`applyMaximumQuality`). Hasta
            // entonces — y si esa lectura no llega — vale el
            // sin-tope: `.zero` + pico ilimitado.
            forceMaximumQualityIDs.insert(id)
            playerItem.preferredMaximumResolution = .zero
            playerItem.preferredPeakBitRate = 0
        } else {
            // Ítem 10/15: sin tope salvo en «compatible», que capa a
            // 1080 en el lado corto (los shorts son verticales:
            // 1080×1920), como manda la preferencia portada de
            // sousvide v0.2.1. En «auto» y «mejor calidad»,
            // `.zero` = sin límite: la variante más alta manda.
            switch PlaybackPreferences.formatPreference {
            case "compatible":
                playerItem.preferredMaximumResolution = CGSize(width: 1080, height: 1920)
            default:
                playerItem.preferredMaximumResolution = .zero
            }
        }
        let player = AVPlayer(playerItem: playerItem)
        player.isMuted = isMuted
        player.actionAtItemEnd = .pause
        players[id] = player
        playerItems[id] = playerItem

        let statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if item.status == .readyToPlay {
                    self.readyIDs.insert(id)
                    self.applyAudioPick(item: item, id: id)
                    if self.currentID == id {
                        self.players[id]?.play()
                    }
                } else if item.status == .failed {
                    // Se suelta el reproductor y se baja un
                    // peldaño: si no, el fallo quedaría pegado al
                    // ítem toda la sesión.
                    self.teardown(id: id)
                    self.descendOrFail(id: id)
                }
            }
        }
        let transportObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentID == id else { return }
                self.currentIsPlaying = player.timeControlStatus != .paused
            }
        }
        observations[id] = [statusObservation, transportObservation]

        let timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, self.currentID == id else { return }
                if player.timeControlStatus == .playing {
                    self.watchedSeconds[id, default: 0] += 0.25
                }
                guard let duration = self.playerItems[id]?.duration.seconds,
                      duration.isFinite, duration > 0
                else { return }
                self.currentTime = time.seconds
                self.currentDuration = duration
                self.currentProgress = min(max(time.seconds / duration, 0), 1)
            }
        }
        timeObservers[id] = timeObserver

        var tokens: [NSObjectProtocol] = []
        tokens.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                playerItem.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                if self.currentID == id {
                    player.play()
                }
            }
        })
        tokens.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // El mismo ítem puede avisar dos veces del mismo
                // fallo: un solo descenso por instalación.
                let key = ObjectIdentifier(playerItem)
                guard !self.descendedInstalls.contains(key) else { return }
                self.descendedInstalls.insert(key)
                if self.descendedInstalls.count > 64 {
                    self.descendedInstalls.removeAll()
                    self.descendedInstalls.insert(key)
                }
                self.teardown(id: id)
                self.descendOrFail(id: id)
            }
        })
        notificationObservers[id] = tokens

        fetchManifestAudio(url: url, id: id)
    }

    // MARK: - Seek, fotogramas y 2× (ítems 7, 8 y 9)

    /// Salto a una fracción de la duración (la barra arrastrable).
    private var scrubWasPlaying = false

    /// Arrastre de la barra (v0.1.12): pausa el video y permite
    /// hacer seek continuo con el dedo para ver la secuencia
    /// fotograma a fotograma; al soltar reanuda si estaba sonando.
    func beginScrub() {
        guard let currentID, let player = players[currentID] else { return }
        clearHoldSpeed()
        scrubWasPlaying = player.timeControlStatus != .paused
        if scrubWasPlaying {
            player.pause()
        }
    }

    func endScrub() {
        guard let currentID, let player = players[currentID] else { return }
        let resume = scrubWasPlaying
        scrubWasPlaying = false
        if resume {
            player.play()
        }
    }

    func seek(toFraction fraction: Double) {
        guard let currentID, let player = players[currentID],
              let duration = playerItems[currentID]?.duration.seconds,
              duration.isFinite, duration > 0
        else { return }
        let target = CMTime(seconds: min(max(fraction, 0), 1) * duration, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Salto relativo (doble toque en los tercios: ∓10 s).
    func seek(bySeconds delta: Double) {
        guard let currentID, let player = players[currentID] else { return }
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        let duration = playerItems[currentID]?.duration.seconds ?? 0
        let upper = duration.isFinite && duration > 0 ? duration - 0.1 : .greatestFiniteMagnitude
        let target = CMTime(seconds: min(max(now + delta, 0), upper), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Un fotograma adelante/atrás sobre el ítem actual, solo en
    /// pausa. En v0.1.1 era `item.step(byCount:)`, que en HLS
    /// prácticamente no responde (P0-3 de v0.1.2: los botones «no
    /// hacían nada»). Ahora es un seek preciso de ±1/fps con
    /// tolerancias cero; el fps sale del `nominalFrameRate` de la
    /// pista de video (cacheado por ítem) y si no se conoce se
    /// asume 30. Si el ítem no puede, el seek no hace nada visible
    /// — y así se queda: sin errores.
    func stepFrame(by count: Int) {
        guard let currentID, let player = players[currentID],
              player.timeControlStatus == .paused,
              let item = playerItems[currentID]
        else { return }
        let fps = frameRate(for: currentID, item: item)
        let step = 1.0 / Double(fps > 1 ? fps : 30)
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        var target = now + step * Double(count)
        let duration = item.duration.seconds
        if duration.isFinite, duration > 0 {
            target = min(target, duration)
        }
        target = max(target, 0)
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private var frameRateCache: [String: Float] = [:]

    private func frameRate(for id: String, item: AVPlayerItem) -> Float {
        if let cached = frameRateCache[id] { return cached }
        let rate = item.asset.tracks(withMediaType: .video).first?.nominalFrameRate ?? 0
        if rate > 1 { frameRateCache[id] = rate }
        return rate
    }

    /// Toque sostenido = 2× mientras dura. Solo si el ítem está
    /// sonando (en pausa no hay nada que acelerar, y el toque debe
    /// seguir siendo toque). Al soltar — o al pausar, cambiar de
    /// ítem o irse la vista — la velocidad vuelve a 1× siempre.
    func setHoldSpeed(_ active: Bool) {
        guard let currentID, let player = players[currentID] else { return }
        if active {
            guard player.timeControlStatus != .paused else { return }
            holdSpeedActive = true
            player.rate = 2.0
        } else {
            clearHoldSpeed()
            if player.timeControlStatus != .paused {
                player.rate = 1.0
            }
            // La soltada del sostenido no debe leerse como el
            // toque simple que pausa: se traga el siguiente toque.
            suppressTapUntil = Date().addingTimeInterval(0.3)
        }
    }

    private func clearHoldSpeed() {
        holdSpeedActive = false
    }

    /// ¿El toque simple que llega ahora es la soltada de un
    /// sostenido 2×? Se consume una sola vez.
    func consumeTapSuppression() -> Bool {
        guard let until = suppressTapUntil else { return false }
        suppressTapUntil = nil
        return Date() < until
    }

    // MARK: - Audio original (portado de sousvide 0.2.1)

    private func applyAudioPick(item: AVPlayerItem, id: String) {
        guard let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible),
              !group.options.isEmpty,
              let pick = audioPick(in: group, id: id)
        else { return }
        item.select(pick, in: group)
    }

    private func audioPick(in group: AVMediaSelectionGroup, id: String) -> AVMediaSelectionOption? {
        if let manifestAudio = manifestAudio[id],
           let language = manifestAudio.originalLanguage,
           let pick = Self.option(in: group, language: language, dubbed: manifestAudio.dubbedLanguages) {
            return pick
        }
        return Self.originalAudioOption(in: group)
    }

    private static func option(
        in group: AVMediaSelectionGroup,
        language: String,
        dubbed: Set<String>
    ) -> AVMediaSelectionOption? {
        func tag(of option: AVMediaSelectionOption) -> String {
            (option.extendedLanguageTag ?? option.locale?.identifier ?? "")
                .replacingOccurrences(of: "_", with: "-")
                .lowercased()
        }
        let target = language.lowercased()
        let options = group.options
        if let exact = options.first(where: { tag(of: $0) == target }) {
            return exact
        }
        let base = target.split(separator: "-").first.map(String.init) ?? target
        let candidates = options.filter {
            (tag(of: $0).split(separator: "-").first.map(String.init) ?? "") == base
                && !dubbed.contains(tag(of: $0))
        }
        if candidates.count == 1 { return candidates.first }
        return candidates.first(where: { !$0.displayName.lowercased().contains("dubbed") })
    }

    private static func originalAudioOption(in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        let options = group.options
        func isDub(_ option: AVMediaSelectionOption) -> Bool {
            option.displayName.lowercased().contains("dubbed")
        }
        if let original = options.first(where: {
            $0.displayName.lowercased().contains("original")
        }) {
            return original
        }
        if let fallback = group.defaultOption, !isDub(fallback) {
            return fallback
        }
        let nonDubs = options.filter { !isDub($0) }
        return nonDubs.count == 1 ? nonDubs.first : nil
    }

    /// Aplica al ítem la fijación de calidad máxima de v0.1.8:
    /// pico de bitrate sin límite (0) y, si la lectura del
    /// manifiesto ya conoce la rendición más alta que ofrece el
    /// maestro de ESTE video, esa resolución como máxima; si
    /// aún no (o nunca llega), el sin-tope (`.zero`).
    private func applyMaximumQuality(id: String) {
        guard forceMaximumQualityIDs.contains(id),
              let item = playerItems[id]
        else { return }
        item.preferredPeakBitRate = 0
        if let top = manifestTopResolution[id] {
            item.preferredMaximumResolution = top
        } else {
            item.preferredMaximumResolution = .zero
        }
    }

    /// Lee solo el principio del manifiesto maestro (petición por
    /// rango: si la URL no es una lista HLS, se descarta sin bajar
    /// el video) y extrae idioma original y doblajes — y, desde
    /// v0.1.8, también la rendición más alta que el maestro
    /// ofrece, de la MISMA lectura.
    private func fetchManifestAudio(url: URL, id: String) {
        let headers = playbackHeaders[id] ?? [:]
        Task { [weak self] in
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            for (field, value) in headers {
                request.setValue(value, forHTTPHeaderField: field)
            }
            request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let text = String(data: data, encoding: .utf8),
                  text.contains("#EXT-X-MEDIA") || text.contains("#EXT-X-STREAM-INF")
            else { return }
            guard let self else { return }
            if let top = Self.parseManifestTopResolution(text) {
                self.manifestTopResolution[id] = top
                self.applyMaximumQuality(id: id)
            }
            guard text.contains("#EXT-X-MEDIA") else { return }
            self.manifestAudio[id] = Self.parseManifestAudio(text)
            // Aplicación tardía si el ítem ya estaba listo sin la señal.
            if let item = self.playerItems[id], item.status == .readyToPlay {
                self.applyAudioPick(item: item, id: id)
            }
        }
    }

    /// La resolución más alta de las variantes del manifiesto
    /// maestro (`RESOLUTION=` de cada `#EXT-X-STREAM-INF`),
    /// comparando por superficie; nil si el manifiesto no
    /// declara ninguna (la fijación cae entonces al sin-tope).
    private static func parseManifestTopResolution(_ text: String) -> CGSize? {
        var best: CGSize?
        for line in text.components(separatedBy: "\n") {
            guard line.hasPrefix("#EXT-X-STREAM-INF:") else { continue }
            guard let raw = parseAttributeList(line)["RESOLUTION"] else { continue }
            let parts = raw.split(separator: "x")
            guard parts.count == 2,
                  let width = Double(String(parts[0])),
                  let height = Double(String(parts[1])),
                  width > 0, height > 0
            else { continue }
            let size = CGSize(width: width, height: height)
            if let current = best,
               current.width * current.height >= size.width * size.height {
                continue
            }
            best = size
        }
        return best
    }

    private static func parseManifestAudio(_ text: String) -> ManifestAudio {
        var originalLanguage: String?
        var dubbed = Set<String>()
        for line in text.components(separatedBy: "\n") {
            guard line.hasPrefix("#EXT-X-MEDIA:"), line.contains("TYPE=AUDIO") else { continue }
            let attributes = parseAttributeList(line)
            guard let language = attributes["LANGUAGE"] else { continue }
            let name = (attributes["NAME"] ?? "").lowercased()
            let contentId = attributes["YT-EXT-AUDIO-CONTENT-ID"] ?? ""
            let isDubbed = name.contains("dubbed") || contentId.hasSuffix(".3")
                || line.contains("acont=dubbed") || line.contains("acont%3Ddubbed")
            let isOriginal = name.contains("original") || contentId.hasSuffix(".4")
                || line.contains("acont=original") || line.contains("acont%3Doriginal")
            if isOriginal {
                if originalLanguage == nil { originalLanguage = language }
            } else if isDubbed {
                dubbed.insert(language.lowercased())
            }
        }
        return ManifestAudio(originalLanguage: originalLanguage, dubbedLanguages: dubbed)
    }

    private static func parseAttributeList(_ line: String) -> [String: String] {
        var result: [String: String] = [:]
        var parts: [String] = []
        var current = ""
        var quoted = false
        for character in line {
            if character == "\"" { quoted.toggle() }
            if character == ",", !quoted {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        parts.append(current)
        for part in parts {
            guard let equals = part.firstIndex(of: "=") else { continue }
            let key = String(part[part.startIndex..<equals]).trimmingCharacters(in: .whitespaces)
            var value = String(part[part.index(after: equals)...])
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count > 1 {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }
}
