import Foundation

enum FillMode: String {
    case fill
    case fit

    var isFill: Bool { self == .fill }
}

/// El modelo de una lista de shorts (Para ti / Siguiendo / una
/// búsqueda): páginas de la fuente, deduplicación, «vistos» una sola
/// vez por sesión y las acciones sociales con UI optimista y
/// reversión si la fuente dice que no.
@MainActor
final class ShortsFeedModel: ObservableObject {
    enum Mode: Equatable {
        case feed
        case following
        case search(String)
        case saved
    }

    @Published private(set) var items: [ShortItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var availability: SourceAvailability = .ready
    @Published var errorMessage: String?
    /// Fallo de CARGA sin nada que enseñar (v0.1.3, frente C):
    /// vive en el estado vacío, en línea, con su Recargar. Jamás
    /// es una alerta modal.
    @Published private(set) var loadErrorMessage: String?
    /// Aviso transitorio no modal para fallos de ACCIONES
    /// (like/guardar/seguir) ya revertidas: una banda que se va
    /// sola, en vez de la alerta «Algo falló» de antes.
    @Published var notice: Notice?

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }
    /// La lista quedó vacía porque la fuente fue FRENADA, no
    /// porque no haya contenido (P1-5 de v0.1.2): el estado vacío
    /// enseña otro mensaje y Recargar reintenta de verdad.
    @Published private(set) var emptyIsThrottled = false
    /// Modo de encaje por ítem cuando Enrique lo cambia en el riel;
    /// si no hay entrada manda el ajuste por defecto.
    @Published private(set) var fillOverrides: [String: FillMode] = [:]

    let source: ShortSource
    let mode: Mode

    /// Búfer mínimo que una carga intenta juntar antes de
    /// conformarse (v0.1.4, P0-4): si una página trae menos y
    /// hay cursor, el modelo pide la siguiente ENSEGUIDA, sin
    /// esperar a que Enrique deslice hasta el final de una
    /// lista famélica (con 1-3 ítems ni hay scroll que lo
    /// dispare). La auto-continuación está acotada: unas pocas
    /// páginas por carga, y un vacío frenado la corta.
    private static let bufferMinimum = 6
    private static let maxAutoPages = 3

    private var cursor: String?
    private var exhausted = false
    private var emptyAppends = 0
    private var seenIDs: Set<String> = []
    private var started = false

    init(source: ShortSource, mode: Mode) {
        self.source = source
        self.mode = mode
    }

    // MARK: - Carga

    func loadInitial() async {
        guard !started else { return }
        started = true
        await reload()
    }

    func reload() async {
        availability = await source.availability()
        guard availability.isReady else {
            items = []
            emptyIsThrottled = false
            loadErrorMessage = nil
            return
        }
        isLoading = true
        errorMessage = nil
        loadErrorMessage = nil
        cursor = nil
        exhausted = false
        emptyAppends = 0
        do {
            // Recarga = gesto manual (o la primera carga):
            // fresh — el puente no sirve su caché SWR (P0-5).
            let page = try await fetchPage(cursor: nil, fresh: true)
            items = Self.dedup(page.items)
            cursor = page.nextCursor
            // Un vacío FRENADO no agota nada ni es «no hay
            // shorts»: se marca para que la vista lo diga tal
            // cual y Recargar reintente esta misma página.
            emptyIsThrottled = page.items.isEmpty && page.throttled
            if page.items.isEmpty && !page.throttled { exhausted = true }
            if page.nextCursor == nil && !page.items.isEmpty
                && (mode != .feed || source.id == "instagram") {
                exhausted = true
            }
            // P0-4: si la primera página salió famélica y hay
            // cursor, se sigue pidiendo hasta juntar el búfer.
            // Salvo vacío FRENADO: ahí Meta está diciendo
            // «espera» y la auto-continuación sería martillar;
            // el reintento es el Recargar de Enrique.
            if !(page.items.isEmpty && page.throttled) {
                await pumpBuffer()
            }
            if !items.isEmpty { emptyIsThrottled = false }
        } catch {
            // Frente C: un fallo de carga (timeout del puente
            // incluido) va al estado vacío en línea si no hay
            // nada que enseñar; con ítems en pantalla ni eso.
            if items.isEmpty {
                loadErrorMessage = Self.message(for: error)
            }
        }
        isLoading = false
    }

    func refresh() async {
        guard availability.isReady else {
            await reload()
            return
        }
        do {
            // Pull-to-refresh = recarga manual: fresh (P0-5).
            let page = try await fetchPage(cursor: nil, fresh: true)
            let known = Set(items.map(\.id))
            let fresh = page.items.filter { !known.contains($0.id) }
            if !fresh.isEmpty {
                items = fresh + items
            }
            errorMessage = nil
        } catch {
            // Frente C: refrescar con ítems en pantalla es fondo;
            // un fallo (lentitud del puente incluida) se traga en
            // silencio. Sin modal, sin estado: la lista sigue.
        }
    }

    func loadMoreIfNeeded(current: ShortItem) async {
        guard availability.isReady, !isLoadingMore, !exhausted else { return }
        guard let index = items.firstIndex(where: { $0.id == current.id }),
              index >= items.count - 2
        else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await fetchPage(cursor: cursor, fresh: false)
            absorb(page)
            // P0-4: una página famélica con cursor no espera al
            // siguiente deslizamiento: se sigue hasta el búfer.
            await pumpBuffer()
        } catch {
            // Frente C: paginar es fondo. Si el puente va lento,
            // la página simplemente no llega y el siguiente
            // asentamiento lo reintenta; nada de alertas.
        }
    }

    /// Absorbe una página de continuación: avanza el cursor,
    /// deduplica contra lo que hay y aplica las reglas de
    /// agotado de siempre. Devuelve cuántos ítems NUEVOS trajo.
    @discardableResult
    private func absorb(_ page: ShortPage) -> Int {
        cursor = page.nextCursor ?? cursor
        let known = Set(items.map(\.id))
        let fresh = page.items.filter { !known.contains($0.id) }
        items.append(contentsOf: fresh)
        if page.throttled {
            // Página cortada por freno del upstream: no
            // cuenta como remuestreo vacío ni agota el feed
            // aunque no trajera cursor — el cursor ya quedó
            // apuntando a la página por reintentar.
            if !fresh.isEmpty { emptyAppends = 0 }
        } else if page.nextCursor == nil && fresh.isEmpty {
            emptyAppends += 1
            // El feed de inicio no pagina (remuestrea): dos
            // remuestreos sin nada nuevo = se acabó por ahora.
            if emptyAppends >= 2 { exhausted = true }
        } else if page.nextCursor == nil && (mode != .feed || source.id == "instagram") {
            // Sin cursor no hay más página: en «Siguiendo»,
            // Buscar y Guardados siempre, y en el «Para ti»
            // de Instagram también (su cursor es el max_id de
            // Meta: nil = upstream agotado de verdad).
            exhausted = true
        }
        if !fresh.isEmpty { emptyAppends = 0 }
        return fresh.count
    }

    /// La auto-continuación de P0-4: mientras la lista quede
    /// por debajo del búfer mínimo y haya cadena viva, pide la
    /// siguiente página ENSEGUIDA. Acotada a `maxAutoPages` por
    /// carga y cortada por un vacío frenado (Meta diciendo
    /// «espera»: nada de martillar) o por un error (fondo: se
    /// traga, como el loadMore de siempre).
    private func pumpBuffer() async {
        var auto = 0
        while items.count < Self.bufferMinimum,
              cursor != nil, !exhausted, auto < Self.maxAutoPages {
            auto += 1
            do {
                let page = try await fetchPage(cursor: cursor, fresh: false)
                let added = absorb(page)
                if added == 0 && page.throttled { break }
            } catch {
                break
            }
        }
    }

    private func fetchPage(cursor: String?, fresh: Bool) async throws -> ShortPage {
        switch mode {
        case .feed:
            return try await source.feedPage(cursor: cursor, fresh: fresh)
        case .following:
            return try await source.followingPage(cursor: cursor, fresh: fresh)
        case .search(let query):
            guard let youtube = source as? YouTubeShortsSource else {
                throw ShortSourceError.unsupported
            }
            return try await youtube.searchPage(query: query, cursor: cursor)
        case .saved:
            return try await source.savedPage(cursor: cursor)
        }
    }

    // MARK: - Vistos y detalle

    func markSeenIfNeeded(_ item: ShortItem) {
        guard !seenIDs.contains(item.id) else { return }
        seenIDs.insert(item.id)
        Task { await source.markSeen(item) }
    }

    /// El detalle que el pool aprende al resolver la reproducción
    /// (conteos y estado del espectador) se vuelca al ítem sin pisar
    /// lo que Enrique ya haya tocado en esta sesión.
    func applyDetail(id: String, detail: ShortDetail) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if let likes = detail.likeCount { items[index].likeCount = likes }
        if let comments = detail.commentCount { items[index].commentCount = comments }
        if let liked = detail.liked { items[index].liked = liked }
        if let following = detail.following { items[index].following = following }
        if items[index].channelAvatarURL == nil, let avatar = detail.channelAvatarURL {
            items[index].channelAvatarURL = avatar
        }
        if items[index].channelHandle == nil, let handle = detail.channelHandle {
            items[index].channelHandle = handle
        }
    }

    /// El conteo de comentarios del ítem que se hace actual
    /// (frente E): si el feed no lo trajo y la resolución tampoco
    /// lo aprendió, se pide UNA vez por ítem a la fuente (que lo
    /// cachea). Instagram lo trae en el feed y ni entra aquí.
    private var commentCountRequested: Set<String> = []

    func ensureCommentCount(_ item: ShortItem) {
        guard item.commentCount == nil,
              !commentCountRequested.contains(item.id)
        else { return }
        commentCountRequested.insert(item.id)
        Task {
            if let count = await source.commentCount(for: item),
               let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].commentCount = count
            }
        }
    }

    /// El pool avisa de que un ítem dejó de ser el actual con sus
    /// segundos vistos: se convierte en la señal de la fuente.
    func reportViewing(id: String, watchedSeconds: Double) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        recordViewingSignal(item, watchedSeconds: watchedSeconds)
        Task { await source.reportViewing(item, watchedSeconds: watchedSeconds) }
    }

    // MARK: - Aprendizaje local (v0.1.9)

    /// Las señales de afinidad SOLO se registran para YouTube:
    /// Instagram no aprende ni se reordena (su fuente queda
    /// intacta). Todo queda en el dispositivo (`AffinityStore`).
    private var learnsAffinity: Bool { source.id == "youtube" }

    private func recordAffinity(_ item: ShortItem, delta: Double) {
        guard learnsAffinity, delta != 0 else { return }
        AffinityStore.shared.record(
            channelID: item.channelID,
            topics: TopicExtractor.topics(fromTitle: item.title, keywords: item.keywords),
            delta: delta
        )
    }

    /// La señal de visionado al SALIR de un vídeo (cambio de
    /// página en el pager o paso a segundo plano, vía el
    /// `flushViewing` del pool): % visto = segundos sonados /
    /// duración — los segundos SUMAN los bucles, así que un
    /// vídeo visto entero dos veces pasa del 100 %.
    /// - ≥90 %: +1. Con bucle completo extra (≥180 %): +0,5 más.
    /// - Salto rápido (<2 s sonados o <25 %): −1.
    /// - Parcial intermedio: 0 (neutro, no se registra nada).
    private func recordViewingSignal(_ item: ShortItem, watchedSeconds: Double) {
        guard learnsAffinity else { return }
        let duration = item.duration ?? 0
        let fraction = duration > 0 ? watchedSeconds / duration : 0
        if watchedSeconds < 2 || (duration > 0 && fraction < 0.25) {
            recordAffinity(item, delta: -1)
        } else if duration > 0, fraction >= 0.9 {
            recordAffinity(item, delta: fraction >= 1.8 ? 1.5 : 1)
        }
    }

    // MARK: - Acciones sociales

    func toggleLike(_ item: ShortItem) async {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let target = !items[index].liked
        let previousLiked = items[index].liked
        let previousCount = items[index].likeCount
        items[index].liked = target
        if let count = items[index].likeCount {
            items[index].likeCount = max(0, count + (target ? 1 : -1))
        }
        do {
            if let confirmed = try await source.setLiked(items[index], liked: target) {
                items[index].likeCount = confirmed
            }
            // Señal de afinidad (v0.1.9), solo si la fuente la
            // confirmó: dar «me gusta» +2; quitarlo −1 (la
            // mitad: revierte parte, no todo).
            recordAffinity(items[index], delta: target ? 2 : -1)
        } catch {
            items[index].liked = previousLiked
            items[index].likeCount = previousCount
            showNotice(for: error)
        }
    }

    /// Doble toque: solo suma «me gusta» (si ya lo tiene, no lo
    /// quita: el gesto es de celebrar, no un interruptor).
    func likeFromDoubleTap(_ item: ShortItem) async {
        guard !item.liked else { return }
        await toggleLike(item)
    }

    /// Guardar/quitar de guardados, optimista como el «me gusta».
    /// En la pestaña Guardados, quitar un ítem lo saca de la
    /// lista en el acto (ya no pertenece a ella).
    func toggleSaved(_ item: ShortItem) async {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let target = !items[index].isSaved
        items[index].isSaved = target
        if mode == .saved, !target {
            items.remove(at: index)
        }
        do {
            try await source.setSaved(item, saved: target)
            // Señal de afinidad (v0.1.9), solo confirmada:
            // guardar +1,5; quitar de guardados −0,75 (la mitad).
            recordAffinity(item, delta: target ? 1.5 : -0.75)
        } catch {
            if mode == .saved, !target {
                // Reinsertar donde estaba si la fuente dijo que no.
                items.insert(item, at: min(index, items.count))
                if let restored = items.firstIndex(where: { $0.id == item.id }) {
                    items[restored].isSaved = true
                }
            } else if let current = items.firstIndex(where: { $0.id == item.id }) {
                items[current].isSaved = !target
            }
            showNotice(for: error)
        }
    }

    func toggleFollowing(_ item: ShortItem) async {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let target = !(items[index].following ?? false)
        let channelID = items[index].channelID
        do {
            let confirmed = try await source.setFollowing(items[index], following: target)
            // El estado confirmado se aplica a todos los ítems del
            // mismo canal que haya en la lista.
            for i in items.indices where items[i].channelID == channelID {
                items[i].following = confirmed
            }
        } catch {
            showNotice(for: error)
        }
    }

    /// El aviso transitorio de una acción revertida (frente C):
    /// la vista lo enseña como banda que se va sola. Las
    /// cancelaciones ni eso.
    private func showNotice(for error: Error) {
        guard let text = Self.message(for: error) else { return }
        notice = Notice(text: text)
    }

    // MARK: - Encaje

    func fillMode(for item: ShortItem, defaultMode: FillMode) -> FillMode {
        fillOverrides[item.id] ?? defaultMode
    }

    func toggleFillMode(for item: ShortItem, defaultMode: FillMode) {
        let current = fillMode(for: item, defaultMode: defaultMode)
        fillOverrides[item.id] = current.isFill ? .fit : .fill
    }

    // MARK: - Utilidades

    private static func dedup(_ items: [ShortItem]) -> [ShortItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    /// El mensaje enseñable de un error, o nil si NO debe
    /// enseñarse: las cancelaciones (de tarea o de URLSession)
    /// nunca son un fallo para el usuario — son la app
    /// interrumpiendo su propio trabajo al cambiar de ítem o de
    /// pestaña (en v0.1.0 salía la alerta «(Swift.CancellationError
    /// error 1.)»).
    static func message(for error: Error) -> String? {
        if error.isCancellation { return nil }
        switch error {
        case let error as ShortSourceError:
            return error.userMessage
        case let error as SousVideError:
            return error.userMessage
        case let error as BridgeError:
            return error.userMessage
        default:
            // P1 (v0.1.4): el defecto jamás es el texto crudo
            // del error del sistema (salía en inglés en la
            // banda y en los estados). Genérico de la casa.
            return "Algo falló. Inténtalo de nuevo."
        }
    }
}
