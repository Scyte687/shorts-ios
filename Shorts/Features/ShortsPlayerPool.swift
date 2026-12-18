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
@MainActor
final class ShortsPlayerPool: ObservableObject {
    @Published private(set) var currentProgress: Double = 0
    @Published private(set) var currentIsPlaying = false
    /// Fotograma listo por ítem: la celda enseña la miniatura hasta
    /// que el reproductor del ítem actual puede sonar.
    @Published private(set) var readyIDs: Set<String> = []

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
    private var manifestAudio: [String: ManifestAudio] = [:]
    private var observations: [String: [NSKeyValueObservation]] = [:]
    private var timeObservers: [String: Any] = [:]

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
        }
        currentID = item.id
        currentProgress = 0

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
            player.pause()
        }
    }

    func pauseCurrent() {
        guard let currentID else { return }
        players[currentID]?.pause()
    }

    func playCurrent() {
        guard let currentID else { return }
        players[currentID]?.play()
    }

    func pauseAll() {
        for player in players.values { player.pause() }
    }

    private func evict(outside window: Set<String>) {
        for id in Array(players.keys) where !window.contains(id) {
            players[id]?.pause()
            if let observer = timeObservers[id] {
                players[id]?.removeTimeObserver(observer)
            }
            timeObservers[id] = nil
            observations[id]?.forEach { $0.invalidate() }
            observations[id] = nil
            players[id] = nil
            playerItems[id] = nil
            readyIDs.remove(id)
            manifestAudio[id] = nil
        }
    }

    // MARK: - Resolución e instalación

    private func ensureResolved(_ item: ShortItem, source: ShortSource) {
        guard players[item.id] == nil, !resolving.contains(item.id), !failedIDs.contains(item.id) else { return }
        resolving.insert(item.id)
        Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await source.resolvePlayback(item)
                self.resolving.remove(item.id)
                if let detail = resolved.detail {
                    self.onDetail?(item.id, detail)
                }
                self.install(id: item.id, url: resolved.url)
            } catch {
                self.resolving.remove(item.id)
                self.failedIDs.insert(item.id)
            }
        }
    }

    /// Reintento manual de un ítem cuya resolución falló (la celda
    /// enseña el botón cuando el actual es el fallido).
    func retry(_ item: ShortItem, source: ShortSource) {
        failedIDs.remove(item.id)
        ensureResolved(item, source: source)
        if currentID == item.id, let player = players[item.id] {
            player.play()
        }
    }

    private func install(id: String, url: URL) {
        let playerItem = AVPlayerItem(url: url)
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
                    // Se suelta el reproductor: si no, el reintento
                    // encontraría el ítem instalado y no haría nada.
                    self.failedIDs.insert(id)
                    self.readyIDs.remove(id)
                    self.players[id] = nil
                    self.playerItems[id] = nil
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
                self.currentProgress = min(max(time.seconds / duration, 0), 1)
            }
        }
        timeObservers[id] = timeObserver

        NotificationCenter.default.addObserver(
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
        }

        fetchManifestAudio(url: url, id: id)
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

    /// Lee solo el principio del manifiesto maestro (petición por
    /// rango: si la URL no es una lista HLS, se descarta sin bajar
    /// el video) y extrae idioma original y doblajes.
    private func fetchManifestAudio(url: URL, id: String) {
        Task { [weak self] in
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let text = String(data: data, encoding: .utf8),
                  text.contains("#EXT-X-MEDIA")
            else { return }
            let parsed = Self.parseManifestAudio(text)
            guard let self else { return }
            self.manifestAudio[id] = parsed
            // Aplicación tardía si el ítem ya estaba listo sin la señal.
            if let item = self.playerItems[id], item.status == .readyToPlay {
                self.applyAudioPick(item: item, id: id)
            }
        }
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
