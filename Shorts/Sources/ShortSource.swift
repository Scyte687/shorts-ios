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
    var liked: Bool?
    var following: Bool?
    /// El documento completo trae el avatar y el @ del canal, que
    /// el feed de TubeHaus no trae: la vista los adopta si faltan.
    var channelAvatarURL: URL?
    var channelHandle: String?
}

/// El resultado de resolver la reproducción de un ítem: la URL que
/// AVPlayer puede sonar y, si la fuente lo sabe, el detalle.
struct ResolvedPlayback {
    let url: URL
    let detail: ShortDetail?
}

struct ShortPage {
    var items: [ShortItem]
    var nextCursor: String?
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
    /// Resuelve la URL reproducible del ítem (con su escalera, si la
    /// fuente la necesita) y el detalle que se aprende en el intento.
    func resolvePlayback(_ item: ShortItem) async throws -> ResolvedPlayback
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
    /// Solo se llama si `canPostComments` es true.
    func postComment(_ item: ShortItem, text: String) async throws -> ShortComment
}

extension ShortSource {
    func reportViewing(_ item: ShortItem, watchedSeconds: Double) async {}
}
