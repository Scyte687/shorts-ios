import Foundation

/// Un video corto tal como lo ve la interfaz, venga de la fuente que
/// venga. La interfaz NO conoce sousvide ni Instagram: conoce esta
/// forma y el protocolo `ShortSource`.
struct ShortItem: Identifiable, Equatable {
    /// Id dentro de la fuente: el videoId de YouTube o el media_id de
    /// Instagram. La identidad completa es (fuente, id).
    let id: String
    var title: String
    var channelID: String?
    var channelName: String
    var channelHandle: String?
    var channelAvatarURL: URL?
    var thumbnailURL: URL?
    var likeCount: Int?
    var commentCount: Int?
    var liked: Bool = false
    /// Guardado en la lista de la fuente (Instagram: sus guardados
    /// de verdad vía el puente; YouTube: la lista «Ver más tarde»
    /// de sousvide). Lo marcan las fuentes al construir la página.
    var isSaved: Bool = false
    /// Cuándo se publicó, si la fuente lo dice: ordena el
    /// «Siguiendo» agregado de YouTube (mezcla de canales).
    var publishedAt: Date?
    /// nil = la fuente no lo dice para este ítem (en Instagram el
    /// timeline no trae el estado de seguimiento por ítem).
    var following: Bool?
    var duration: Double?
    /// Palabras del ítem para la señal de gustos de TubeHaus (sus
    /// `tags`); vacío cuando la fuente no las trae.
    var keywords: [String] = []
    /// URL de reproducción directa si la fuente la trae en el feed
    /// (Instagram: el MP4 de su CDN). En YouTube es nil y la URL se
    /// resuelve contra el documento de watch al acercarse el ítem.
    var directVideoURL: URL?
    var shareURL: URL?

    var stableID: String { id }
}

/// Lo que la resolución de reproducción aprende de paso del
/// documento completo (en YouTube, el watch): conteos y estado del
/// espectador, que el feed no trae.
struct ShortDetail: Equatable {
    var likeCount: Int?
    var dislikeCount: Int?
    /// Conteo de comentarios si la resolución lo aprende (frente
    /// E de v0.1.3): el riel de YouTube salía sin número y había
    /// que abrir los comentarios para saberlo.
    var commentCount: Int?
    var liked: Bool?
    var following: Bool?
    /// El documento completo trae el avatar y el @ del canal, que
    /// el feed de TubeHaus no trae: la vista los adopta si faltan.
    var channelAvatarURL: URL?
    var channelHandle: String?
}

/// El resultado de resolver la reproducción de un ítem: la URL que
/// AVPlayer puede sonar y, si la fuente lo sabe, el detalle.
/// `headers` son las cabeceras HTTP que el asset debe mandar
/// (v0.1.6: el `Authorization: Bearer` de TubeHaus en su HLS);
/// vacío en las fuentes cuyas URLs ya van firmadas.
struct ResolvedPlayback {
    let url: URL
    let detail: ShortDetail?
    var headers: [String: String] = [:]
    /// La ruta es un HLS del que hay que forzar la calidad
    /// máxima disponible (v0.1.8): el pool fija en el ítem la
    /// rendición más alta que ofrezca el manifiesto maestro y
    /// el pico de bitrate sin límite. Lo marcan SOLO las rutas
    /// HLS de YouTube (TubeHaus y el respaldo HLS de sousvide);
    /// el progresivo y las demás fuentes quedan como estaban.
    var forceMaximumQuality: Bool = false
}

struct ShortPage {
    var items: [ShortItem]
    var nextCursor: String?
    /// La fuente no pudo completar la página porque el upstream
    /// la frenó (hoy solo el puente de Instagram lo declara): un
    /// vacío FRENADO no es «sin contenido» y jamás agota el feed.
    var throttled: Bool = false
}

struct ShortComment: Identifiable, Equatable {
    let id: String
    var authorName: String
    var authorAvatarURL: URL?
    var text: String
    var likeCount: Int?
    var publishedText: String?
    var isPinned: Bool = false
}

struct ShortCommentsPage {
    var comments: [ShortComment]
    var nextCursor: String?
    var disabled: Bool = false
    var totalCount: Int?
}

enum SourceAvailability: Equatable {
    case ready
    case unavailable(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
    var message: String? {
        if case .unavailable(let text) = self { return text }
        return nil
    }
}

enum ShortSourceError: Error {
    case unsupported
    case message(String)

    var userMessage: String {
        switch self {
        case .unsupported: return "Esta fuente no lo soporta."
        case .message(let text): return text
        }
    }
}

/// Una fuente de shorts. Dos implementaciones: YouTube vía la
/// instancia de sousvide e Instagram vía el puente del CT 225.
/// Cada método mapea SOLO a endpoints que existen de verdad en su
/// backend; lo que no existe no se declara (p. ej. publicar
/// comentarios en YouTube: `canPostComments` es false y la interfaz
/// ni enseña la caja).
protocol ShortSource: AnyObject {
    var id: String { get }
    var displayName: String { get }
    /// ¿Puede la interfaz enseñar la caja de publicar comentarios?
    var canPostComments: Bool { get }

    func availability() async -> SourceAvailability
    /// La página «Para ti» de la fuente.
    func feedPage(cursor: String?) async throws -> ShortPage
    /// La página «Siguiendo» de la fuente.
    func followingPage(cursor: String?) async throws -> ShortPage
    /// «Para ti» en recarga MANUAL: `fresh` le dice a la fuente
    /// que no sirva cachés (el puente de Instagram honra
    /// `fresh=1` saltándose su SWR, v0.1.4 P0-5). La
    /// implementación por defecto lo ignora y sirve la página
    /// normal: solo Instagram tiene caché que saltar.
    func feedPage(cursor: String?, fresh: Bool) async throws -> ShortPage
    /// «Siguiendo» en recarga manual; lo mismo que el anterior.
    func followingPage(cursor: String?, fresh: Bool) async throws -> ShortPage
    /// Resuelve la URL reproducible del ítem para el intento
    /// `attempt` (0 = la primera opción de la escalera; cada
    /// intento siguiente baja un peldaño, como en sousvide
    /// v0.2.1: fuentes en cola, re-resolución HLS, re-resolución
    /// SABR, progresivo…). El pool llama con attempt creciente
    /// cuando una URL falla AL reproducir, no solo al resolver:
    /// un fallo transitorio ya no condena el ítem en la sesión.
    func resolvePlayback(_ item: ShortItem, attempt: Int) async throws -> ResolvedPlayback
    /// Marca el ítem como visto en la fuente (historial de YouTube /
    /// «seen» de Instagram). Silencioso: nunca bloquea ni avisa.
    func markSeen(_ item: ShortItem) async
    /// Reporte de visionado al dejar el ítem: segundos vistos y si
    /// quedó con «me gusta». Lo usa la fuente cuyo feed aprende de
    /// señales (TubeHaus); el resto no hace nada.
    func reportViewing(_ item: ShortItem, watchedSeconds: Double) async
    /// Fija el «me gusta». Devuelve el conteo nuevo si la fuente lo
    /// confirma; si no, nil y la interfaz mantiene su ±1 optimista.
    @discardableResult
    func setLiked(_ item: ShortItem, liked: Bool) async throws -> Int?
    /// Fija el seguimiento del canal/autor del ítem. Devuelve el
    /// estado confirmado por la fuente.
    func setFollowing(_ item: ShortItem, following: Bool) async throws -> Bool
    func comments(_ item: ShortItem, cursor: String?) async throws -> ShortCommentsPage
    /// El conteo de comentarios de un ítem SIN abrir la hoja:
    /// para pintar el número en el riel. Se pide solo del ítem
    /// que se hace actual, una vez por ítem (la fuente cachea).
    /// nil = la fuente ya lo trae en el feed o no puede saberlo.
    func commentCount(for item: ShortItem) async -> Int?
    /// Solo se llama si `canPostComments` es true.
    func postComment(_ item: ShortItem, text: String) async throws -> ShortComment
    /// Guarda (o quita) el ítem en la lista de guardados REAL de
    /// la fuente: Instagram lo guarda en la cuenta vía el puente
    /// (`media_save`); YouTube lo añade a «Ver más tarde» de
    /// sousvide (su biblioteca de playlists).
    func setSaved(_ item: ShortItem, saved: Bool) async throws
    /// La página de guardados de la fuente, ya como ítems.
    func savedPage(cursor: String?) async throws -> ShortPage
    /// La mejor URL de archivo progresivo descargable del ítem, o
    /// nil si solo existe como HLS adaptable (que no se puede
    /// guardar como archivo normal en Fotos). Instagram: el MP4
    /// del feed. YouTube: el progresivo del documento de watch.
    func progressiveDownloadURL(_ item: ShortItem) async throws -> URL?
}

extension ShortSource {
    func reportViewing(_ item: ShortItem, watchedSeconds: Double) async {}

    func feedPage(cursor: String?, fresh: Bool) async throws -> ShortPage {
        try await feedPage(cursor: cursor)
    }

    func followingPage(cursor: String?, fresh: Bool) async throws -> ShortPage {
        try await followingPage(cursor: cursor)
    }

    func commentCount(for item: ShortItem) async -> Int? { nil }

    func setSaved(_ item: ShortItem, saved: Bool) async throws {
        throw ShortSourceError.unsupported
    }

    func savedPage(cursor: String?) async throws -> ShortPage {
        throw ShortSourceError.unsupported
    }

    func progressiveDownloadURL(_ item: ShortItem) async throws -> URL? {
        item.directVideoURL
    }
}
