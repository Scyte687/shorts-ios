import Foundation

// MARK: - Utilidades de decodificación tolerante

/// Fecha que acepta epoch en milisegundos (número) o cadena ISO 8601,
/// porque la API usa ambas formas según la lista.
struct FlexDate: Decodable, Equatable {
    let date: Date?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            date = nil
            return
        }
        if let millis = try? container.decode(Double.self) {
            date = Date(timeIntervalSince1970: millis / 1000)
            return
        }
        if let text = try? container.decode(String.self) {
            date = FlexDate.parseISO(text)
            return
        }
        date = nil
    }

    private static func parseISO(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = withFraction.date(from: text) { return parsed }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}

/// Entero que acepta número o cadena numérica (algunos conteos llegan como texto).
struct FlexInt: Decodable, Equatable {
    let value: Int?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = Int(double)
        } else if let text = try? container.decode(String.self) {
            value = Int(text.filter { $0.isNumber || $0 == "-" })
        } else {
            value = nil
        }
    }
}

// MARK: - Errores

/// Sobre de error de la API nativa: `{ "error": { "code", "message" } }`.
struct APIErrorBody: Decodable {
    struct Detail: Decodable {
        let code: String
        let message: String
    }
    let error: Detail
}

// MARK: - Instancia y autenticación

struct InstanceInfo: Decodable {
    struct Features: Decodable {
        let sponsorblock: Bool?
        let dislikes: Bool?
        let aislist: Bool?
        let invidiousApi: Bool?
        let docs: Bool?
    }
    let version: String
    let access: String?
    let registration: String?
    let firstAccount: Bool?
    let features: Features?
}

struct User: Decodable, Equatable {
    let id: String
    let username: String
    let displayName: String?
    let email: String?
    let avatarUrl: String?
    let role: String?
    let createdAt: String?

    var shownName: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return username
    }
}

struct AuthSessionResponse: Decodable {
    struct SessionInfo: Decodable {
        let id: String
    }
    let accessToken: String
    let tokenType: String?
    let expiresIn: Int?
    let refreshToken: String
    let refreshExpiresAt: String?
    let session: SessionInfo?
    let user: User
}

// MARK: - Tarjetas de video (la forma que usan todas las listas)

struct CardChannel: Decodable, Equatable {
    let id: String?
    let handle: String?
    let displayName: String
    let avatarUrl: String?
}

struct VideoCard: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let type: String
    let duration: Double?
    let progress: Double?
    let views: Int?
    let liveViewers: Int?
    let publishedAt: FlexDate?
    let scheduledAt: FlexDate?
    let startedAt: FlexDate?
    let membersOnly: Bool?
    let channel: CardChannel
    let thumbnailUrl: String?
    let thumbnailLargeUrl: String?

    var isLiveNow: Bool { type == "livestream" && startedAt?.date != nil }
    var isUpcoming: Bool { scheduledAt?.date != nil && startedAt?.date == nil }

    /// Fracción vista (0...1) si la tarjeta trae progreso y duración.
    var progressFraction: Double? {
        guard let progress, let duration, duration > 0 else { return nil }
        return min(max(progress / duration, 0), 1)
    }

    /// Visto a efectos de «Ocultar ya vistos»: el progreso llega al final.
    var isWatched: Bool {
        guard let progressFraction else { return false }
        return progressFraction >= 0.95
    }
}

// MARK: - Feed de inicio y de suscripciones

struct FeedItem: Decodable, Identifiable {
    let video: VideoCard
    var id: String { video.id }
}

struct FeedResponse: Decodable {
    let items: [FeedItem]
}

struct ImportingState: Decodable, Equatable {
    let phase: String
    let done: Int?
    let total: Int?
}

struct SubscriptionsFeedResponse: Decodable {
    let tab: String?
    let items: [VideoCard]
    let nextCursor: String?
    let caughtUp: Bool?
    let subscriptionCount: Int?
    let hasHiddenChannels: Bool?
    let importing: ImportingState?
}

/// Respuesta de `GET /api/feed/live`: la página de directos de la
/// instancia. `live` trae los canales suscritos en directo AHORA (solo
/// en la primera página) e `items` una página de directos ya
/// terminados (los VOD de los streams), paginados con `nextCursor`.
/// En v0.1.2 los directos no salen en el feed de suscripciones: el
/// servidor los movió a esta página.
struct LiveFeedResponse: Decodable {
    let items: [VideoCard]
    let nextCursor: String?
    let live: [VideoCard]
    let caughtUp: Bool?
    let subscriptionCount: Int?
    let importing: ImportingState?
}

/// Respuesta de `GET /api/feed/live-count`: cuántos canales suscritos
/// están en directo ahora (el distintivo de la pestaña Directos).
struct LiveCountResponse: Decodable {
    let count: Int
}

// MARK: - Búsqueda

/// Contenido de un resultado: la unión tolerante de tarjeta de video,
/// canal y playlist; cada `kind` usa solo sus campos.
struct SearchItemContent: Decodable {
    let id: String?
    let title: String?
    let type: String?
    let duration: Double?
    let progress: Double?
    let views: Int?
    let liveViewers: Int?
    let publishedAt: FlexDate?
    let scheduledAt: FlexDate?
    let startedAt: FlexDate?
    let membersOnly: Bool?
    let channel: CardChannel?
    let thumbnailUrl: String?
    let thumbnailLargeUrl: String?
    // Campos de canal
    let name: String?
    let handle: String?
    let avatarUrl: String?
    let subscribers: FlexInt?
    // Campos de playlist
    let videoCount: Int?
    let author: String?

    var stableId: String { id ?? title ?? name ?? UUID().uuidString }

    /// La tarjeta de video equivalente, si el resultado es un video o un short.
    var asCard: VideoCard? {
        guard let id, let title, let channel else { return nil }
        return VideoCard(
            id: id,
            title: title,
            type: type ?? "video",
            duration: duration,
            progress: progress,
            views: views,
            liveViewers: liveViewers,
            publishedAt: publishedAt,
            scheduledAt: scheduledAt,
            startedAt: startedAt,
            membersOnly: membersOnly,
            channel: channel,
            thumbnailUrl: thumbnailUrl,
            thumbnailLargeUrl: thumbnailLargeUrl
        )
    }
}

struct SearchItem: Decodable, Identifiable {
    let kind: String
    let item: SearchItemContent
    var id: String { kind + ":" + item.stableId }
}

struct SearchResponse: Decodable {
    let items: [SearchItem]
    let nextCursor: String?
}

struct SuggestionsResponse: Decodable {
    let query: String
    let suggestions: [String]
}

// MARK: - Biblioteca (playlists)

struct PlaylistRow: Decodable, Identifiable, Equatable {
    let id: String
    let kind: String?
    let title: String
    let videoCount: Int
    let updatedAt: FlexDate?
    let privacy: String?
    let firstVideoId: String?
    let thumbnailUrl: String?

    var systemIcon: String {
        switch kind {
        case "watch_later": return "clock"
        case "liked": return "heart"
        case "history": return "clock.arrow.circlepath"
        default: return "list.bullet"
        }
    }
}

struct PlaylistsResponse: Decodable {
    let playlists: [PlaylistRow]
}

struct PlaylistEntry: Decodable, Identifiable {
    let videoId: String
    let addedAt: FlexDate?
    let progress: Double?
    let title: String?
    let channelId: String?
    let channelTitle: String?
    let duration: Double?
    let views: Int?
    let type: String?
    let publishedAt: FlexDate?
    let membersOnly: Bool?
    let unavailable: Bool?
    let thumbnailUrl: String?

    var id: String { videoId }

    var progressFraction: Double? {
        guard let progress, let duration, duration > 0 else { return nil }
        return min(max(progress / duration, 0), 1)
    }
}

struct PlaylistDocument: Decodable {
    let id: String
    let kind: String?
    let title: String
    let description: String?
    let privacy: String?
    let videoCount: Int?
    let videos: [PlaylistEntry]
    let nextCursor: String?
}

/// Una entrada de la cola de reproducción local (Lote 2): lo justo
/// para enseñarla y para cargar el video cuando le toca. La cola
/// vive en el `PlayerController`, no en el servidor.
struct QueueEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let channelName: String
    let thumbnailUrl: String?
    let duration: Double?

    init(card: VideoCard) {
        id = card.id
        title = card.title
        channelName = card.channel.displayName
        thumbnailUrl = card.thumbnailUrl
        duration = card.duration
    }

    init(entry: PlaylistEntry) {
        id = entry.videoId
        title = entry.title ?? "Video no disponible"
        channelName = entry.channelTitle ?? ""
        thumbnailUrl = entry.thumbnailUrl
        duration = entry.duration
    }
}

// MARK: - Documento de watch

struct WatchPartError: Decodable {
    let code: String
    let message: String
}

struct WatchVideo: Decodable {
    struct LiveInfo: Decodable {
        let now: Bool
        let upcoming: Bool
        let postLiveDvr: Bool?
        let startedAt: String?
        let scheduledAt: String?
    }
    struct Chapter: Decodable {
        let title: String
        let start: Double
    }
    struct CaptionTrack: Decodable {
        let name: String
        let languageCode: String
        let kind: String?
    }
    struct Thumbnails: Decodable {
        let hqdefault: String?
        let hq720: String?
        let maxresdefault: String?
    }
    struct Playability: Decodable {
        let status: String
        let reason: String?
    }

    let title: String
    let description: String?
    let lengthSeconds: Double
    let published: String?
    let type: String
    let live: LiveInfo?
    let chapters: [Chapter]?
    let captions: [CaptionTrack]?
    let thumbnails: Thumbnails?
    let playability: Playability?
}

struct WatchChannel: Decodable {
    let id: String
    let handle: String?
    let name: String
    let avatarUrl: String?
    let subscribers: FlexInt?
    let verified: Bool?
}

struct WatchCounts: Decodable {
    let views: Int?
    let likes: Int?
    let dislikes: Int?
    /// El conteo de comentarios, SI el documento de watch lo
    /// trae (v0.1.3, frente E): el modelo lo decodifica por si
    /// acaso; si viene nil, la fuente pide el conteo al endpoint
    /// de comentarios solo para el ítem actual.
    let comments: Int?
    let liveViewers: Int?
    let liveTitle: String?
}

struct WatchViewer: Decodable, Equatable {
    let rating: Int
    let progress: Double?
    let subscribed: Bool
    let playlists: [String]
}

struct SponsorBlockCategoryPref: Decodable, Equatable {
    let segment: Bool
    let button: Bool
}

struct WatchPreferences: Decodable {
    let autoplay: Bool?
    let seekStep: Double?
    let speed: Double?
    let captions: [String]?
    let quality: String?
    let cellularQuality: String?
    let minimumQuality: String?
    let showDislikes: Bool?
    let sponsorblock: Bool?
    let sponsorblockSegmentsOnHover: Bool?
    let sponsorblockCategories: [String: SponsorBlockCategoryPref]?
}

struct Playback: Decodable {
    struct AirplayPart: Decodable {
        let url: String
    }
    struct ProgressivePart: Decodable {
        let url: String
        let mimeType: String?
        let width: Int?
        let height: Int?
    }
    /// El manifiesto resuelto por el servidor: para VOD «directo» es
    /// un MPD DASH en línea (`kind: "mpd"`, sin URL: AVPlayer no lo
    /// reproduce y no lo decodificamos); para directos y para la
    /// resolución pedida sobre HLS es `{ kind: "url", format: "hls" }`
    /// con la URL del manifiesto, que AVPlayer sí reproduce.
    struct ManifestPart: Decodable {
        let kind: String
        let url: String?
        let format: String?
    }
    /// Datos de directo del documento: solo viene con el manifiesto
    /// DASH (`protocol == "dash"`); con HLS el servidor lo deja a
    /// null («HLS keeps its native window»). `dvrWindowSecs` es la
    /// ventana del manifiesto DASH (hasta 12 h), que AVPlayer no
    /// puede reproducir; la ventana real del HLS que sí suena es la
    /// de su propia lista (medida: 3600 s en directos DVR).
    struct LivePart: Decodable {
        let segmentSecs: Double?
        let dvrWindowSecs: Double?
    }
    let airplay: AirplayPart?
    let progressive: ProgressivePart?
    let manifest: ManifestPart?
    let live: LivePart?
    /// Todos los protocolos por los que este video se puede reproducir
    /// (`dash` / `sabr` / `hls`): la escalera de reserva pide la
    /// resolución sobre `hls` cuando la primera fuente falla.
    let sources: [String]?
    let durationSecs: Double?
    let `protocol`: String?
    let mode: String?
}

struct Segment: Decodable, Identifiable, Equatable {
    let id: String
    let category: String
    let action: String?
    let start: Double
    let end: Double
}

struct WatchDocument: Decodable {
    let id: String
    let video: WatchVideo?
    let channel: WatchChannel?
    let counts: WatchCounts?
    let viewer: WatchViewer?
    let preferences: WatchPreferences?
    let playback: Playback?
    let ticket: String?
    let segments: [Segment]?
    let related: [VideoCard]?
    let pending: [String]?
    let errors: [String: WatchPartError]?
}

struct WatchPatchBody: Encodable {
    var rating: Int?
    var played: Bool?
    var progress: Int?
    var watched: Bool?
}

struct WatchPatchResult: Decodable {
    let viewer: WatchViewer
    let skipped: [String]
}

// MARK: - Suscripciones a canales

/// Un canal de la lista `GET /api/subscriptions` (y la respuesta del
/// alta, `PUT /api/subscriptions/:id`).
struct SubscriptionChannel: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let handle: String?
    let avatar: String?
    let subscribedAt: FlexDate?
}

struct SubscriptionsResponse: Decodable {
    let channels: [SubscriptionChannel]
}

// MARK: - Página de canal

/// El documento de `GET /api/channels/:id`: cabecera del canal y las
/// pestañas que tiene disponibles. Los campos siguen los nombres del
/// servidor (`displayName`, y el conteo de videos viaja como `videos`).
struct ChannelDocument: Decodable {
    let id: String
    let handle: String?
    let displayName: String
    let avatarUrl: String?
    let bannerUrl: String?
    let description: String?
    let subscribers: FlexInt?
    let videoCount: Int?
    let verified: Bool?
    let tags: [String]?
    let tabs: [String]?
    let totalViews: Int?

    enum CodingKeys: String, CodingKey {
        case id, handle, displayName, avatarUrl, bannerUrl, description
        case subscribers, verified, tags, tabs, totalViews
        case videoCount = "videos"
    }
}

/// Una publicación de la pestaña `posts` de un canal: a diferencia del
/// resto de pestañas, sus ítems NO son la unión de búsqueda sino el
/// objeto crudo del post.
struct ChannelPost: Decodable, Identifiable {
    let id: String
    let author: String?
    let authorImage: String?
    let content: String?
    let publishedText: String?
    let likeCount: Int?
    let replyCount: Int?
    let commentCount: Int?
}

struct ChannelPostsResponse: Decodable {
    let items: [ChannelPost]
    let nextCursor: String?
}

// MARK: - Comentarios

struct CommentAuthor: Decodable {
    let channelId: String?
    let handle: String?
    let name: String
    let avatarUrl: String?
    let isVerified: Bool?
}

/// Un comentario de `GET /api/watch/:id/comments`. Las respuestas de un
/// comentario se piden a la misma ruta pasando su `repliesCursor` como
/// `cursor`, y llegan en la misma forma de página.
struct VideoComment: Decodable, Identifiable {
    let id: String
    let author: CommentAuthor
    let isChannelOwner: Bool?
    let isPinned: Bool?
    let isHearted: Bool?
    let text: String
    let publishedText: String?
    let isEdited: Bool?
    let likeCount: Int?
    let replyCount: Int?
    let repliesCursor: String?
}

struct CommentsResponse: Decodable {
    let commentsDisabled: Bool
    let commentCount: Int?
    let comments: [VideoComment]
    let nextCursor: String?
}

// MARK: - Cuenta y preferencias

/// Preferencias completas de la cuenta: el objeto de `GET /api/account`
/// y la respuesta de `PATCH /api/account/preferences`. Es el MISMO que
/// usa la web, así que la app y la web quedan sincronizadas solas.
struct AccountPreferences: Decodable, Equatable {
    var autoplay: Bool? = nil
    var seekStep: Double? = nil
    var speed: Double? = nil
    var captions: [String]? = nil
    var quality: String? = nil
    var cellularQuality: String? = nil
    var minimumQuality: String? = nil
    var colorScheme: String? = nil
    var showDislikes: Bool? = nil
    var sponsorblock: Bool? = nil
    var sponsorblockSegmentsOnHover: Bool? = nil
    var sponsorblockCategories: [String: SponsorBlockCategoryPref]? = nil
    var hideWatched: Bool? = nil
    var watchHistory: Bool? = nil
    var savePlayerPosition: Bool? = nil
    var playbackDiagnostics: Bool? = nil
    var recommendVods: Bool? = nil
    var recommendLive: Bool? = nil
    var recommendStations: Bool? = nil
    var hideAiChannels: Bool? = nil

    // Valores efectivos con los defaults del servidor.
    var autoplayValue: Bool { autoplay ?? false }
    var seekStepValue: Double { seekStep ?? 10 }
    var speedValue: Double { speed ?? 1 }
    var captionsValue: [String] { captions ?? [] }
    var qualityValue: String { quality ?? "auto" }
    var cellularQualityValue: String { cellularQuality ?? "auto" }
    var minimumQualityValue: String { minimumQuality ?? "144p" }
    var showDislikesValue: Bool { showDislikes ?? true }
    var sponsorblockValue: Bool { sponsorblock ?? true }
    var hideWatchedValue: Bool { hideWatched ?? false }
    var watchHistoryValue: Bool { watchHistory ?? true }
    var savePlayerPositionValue: Bool { savePlayerPosition ?? true }
    var colorSchemeValue: String { colorScheme ?? "system" }
    var recommendVodsValue: Bool { recommendVods ?? true }
    var recommendLiveValue: Bool { recommendLive ?? false }
    var recommendStationsValue: Bool { recommendStations ?? true }
    var hideAiChannelsValue: Bool { hideAiChannels ?? true }
}

struct AccountResponse: Decodable {
    let user: User
    let preferences: AccountPreferences
}

/// Cuerpo del PATCH de preferencias: solo viajan las claves con valor
/// (la codificación sintetizada omite los nil) y el servidor las mezcla
/// con las guardadas.
struct PreferencesPatch: Encodable {
    var autoplay: Bool?
    var seekStep: Double?
    var speed: Double?
    var captions: [String]?
    var quality: String?
    var cellularQuality: String?
    var minimumQuality: String?
    var showDislikes: Bool?
    var sponsorblock: Bool?
    var sponsorblockSegmentsOnHover: Bool?
    var hideWatched: Bool?
    var watchHistory: Bool?
    var savePlayerPosition: Bool?
    var colorScheme: String?
    var recommendVods: Bool?
    var recommendLive: Bool?
    var recommendStations: Bool?
    var hideAiChannels: Bool?
}

/// Un valor de parche de preferencias con claves arbitrarias: las de
/// SponsorBlock por categoría (`sponsorblock_<categoria>_segment` y
/// `_button`) no se pueden modelar como campos fijos.
enum PreferenceFieldValue: Encodable {
    case bool(Bool)
    case string(String)

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }
}

/// Cuerpo dinámico del PATCH de preferencias: el diccionario ES el
/// objeto JSON que viaja.
struct DynamicPreferencesPatch: Encodable {
    let fields: [String: PreferenceFieldValue]

    func encode(to encoder: Encoder) throws {
        try fields.encode(to: encoder)
    }
}

/// Las categorías de SponsorBlock, en el orden del servidor, con su
/// nombre en español para Ajustes.
struct SponsorBlockCategoryInfo: Identifiable {
    let key: String
    let label: String
    var id: String { key }
}

enum SponsorBlockCategories {
    static let all: [SponsorBlockCategoryInfo] = [
        SponsorBlockCategoryInfo(key: "sponsor", label: "Patrocinador"),
        SponsorBlockCategoryInfo(key: "selfpromo", label: "Autopromoción"),
        SponsorBlockCategoryInfo(key: "interaction", label: "Interacción (me gusta, suscribirse…)"),
        SponsorBlockCategoryInfo(key: "intro", label: "Introducción"),
        SponsorBlockCategoryInfo(key: "outro", label: "Cierre"),
        SponsorBlockCategoryInfo(key: "preview", label: "Vista previa o resumen"),
        SponsorBlockCategoryInfo(key: "music_offtopic", label: "Música fuera de tema"),
        SponsorBlockCategoryInfo(key: "filler", label: "Relleno"),
        SponsorBlockCategoryInfo(key: "poi_highlight", label: "Momento destacado"),
        SponsorBlockCategoryInfo(key: "exclusive_access", label: "Acceso exclusivo o anticipado"),
    ]
}

/// Valores de calidad que acepta el servidor (los mismos de la web).
enum QualityOptions {
    /// Para `quality` y `cellularQuality`.
    static let preferences = ["auto", "144p", "240p", "360p", "480p", "720p", "1080p", "1440p", "2160p", "max"]
    /// Para `minimumQuality`.
    static let minimums = ["144p", "240p", "360p", "480p", "720p", "1080p", "1440p", "2160p"]

    static func label(_ value: String) -> String {
        switch value {
        case "auto": return "Auto"
        case "max": return "Máx."
        default: return value
        }
    }

    /// Altura en píxeles de un valor «720p»; nil para auto/máx.
    static func height(_ value: String) -> Int? {
        guard value.hasSuffix("p") else { return nil }
        return Int(value.dropLast())
    }
}
