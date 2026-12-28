import Foundation

/// Fuente Instagram: los Reels de la cuenta secundaria de consumo a
/// través de **PuenteReels** (CT 232, `igpuente`, 10.5.6.244:8787),
/// el servicio que lee el feed GraphQL del cliente web con las cookies
/// capturadas a mano en el CT, sale por proxy y sirve una caché local
/// que se refresca 2–4 veces al día, además de comentarios y like/unlike.
///
/// Esta fuente no habla con Instagram ni conoce sus tokens: solo lee
/// `GET /feed`, `GET /comments` y `POST /like` del puente con su
/// Bearer token. El contrato del feed es `schema_version: 1` con
/// `items[]` que ya traen `video_url` reproducible, portada, autor,
/// texto, permalink, duración, fecha y contadores. Se pueden leer
/// comentarios y dar/quitar me gusta en la cuenta secundaria; el
/// puente no publica comentarios ni sigue/guarda ni busca, así que la
/// interfaz oculta esas acciones (`supportsFollow` etc. = false).
final class InstagramShortsSource: ShortSource {
    let id = "instagram"
    let displayName = "Instagram"
    let canPostComments = false
    let supportsLikes = true
    let supportsComments = true
    let supportsFollow = true
    let supportsSaving = false

    private let bridge = BridgeClient()
    private struct CachedComments {
        let page: ShortCommentsPage
        let expiresAt: Date
    }
    private var commentsCache: [String: CachedComments] = [:]

    func availability() async -> SourceAvailability {
        do {
            let status = try await bridge.status()
            if status.killSwitch == true || status.state == "detenido" {
                return .unavailable("El puente de Instagram está detenido (kill-switch). Quítalo en el CT 232 para reanudar.")
            }
            switch status.state {
            case "sesion_caida":
                return .unavailable(
                    "La sesión de Instagram del puente caducó o Meta pidió una verificación. Hay que recapturar las cookies a mano en el CT 232."
                )
            case "ok", "degradado", "inicial":
                if status.cache?.exists == true {
                    return .ready
                }
                return .unavailable(
                    "El puente de Instagram aún no tiene reels en caché. Se llenará en la próxima ventana automática."
                )
            default:
                return .unavailable("El puente de Instagram no está listo (\(status.state)).")
            }
        } catch {
            // P1 (v0.1.4): el mensaje del puente ya viene en
            // español de la casa; el resto cae a una frase
            // genérica, nunca al localizedDescription crudo.
            return .unavailable((error as? BridgeError)?.userMessage ?? "No se pudo conectar con el puente.")
        }
    }

    func feedPage(cursor: String?) async throws -> ShortPage {
        try await page(cursor: cursor, fresh: cursor == nil)
    }

    func followingPage(cursor: String?) async throws -> ShortPage {
        // El feed del puente ya es el feed de Reels de la cuenta
        // secundaria (cuentas seguidas + recomendaciones). La
        // pestaña «Siguiendo» muestra ese mismo feed paginado.
        try await page(cursor: cursor, fresh: cursor == nil)
    }

    func feedPage(cursor: String?, fresh: Bool) async throws -> ShortPage {
        try await page(cursor: cursor, fresh: fresh)
    }

    func followingPage(cursor: String?, fresh: Bool) async throws -> ShortPage {
        try await page(cursor: cursor, fresh: fresh)
    }

    private func page(cursor: String?, fresh: Bool) async throws -> ShortPage {
        do {
            // `fresh` pide al puente el siguiente tramo de su
            // rotación persistida (así iPhone/iPad/recarga reciben
            // reels distintos); el cursor "next" sigue con el tramo
            // siguiente en directo, sin descargar cientos de golpe.
            let response = try await bridge.feed(cursor: cursor, fresh: fresh)
            return ShortPage(
                items: response.items.map(Self.makeItem),
                nextCursor: response.nextCursor
            )
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    /// Intento 0: la URL directa del feed (MP4 del CDN de Meta). Si
    /// falla AL reproducir, los intentos siguientes releen el feed
    /// del puente por si la URL firmada se renovó en la última carga.
    func resolvePlayback(_ item: ShortItem, attempt: Int) async throws -> ResolvedPlayback {
        if attempt == 0, let direct = item.directVideoURL {
            return ResolvedPlayback(url: direct, detail: nil)
        }
        do {
            let response = try await bridge.feed()
            guard let fresh = response.items.first(where: { $0.id == item.id }),
                  let raw = fresh.videoUrl,
                  let url = URL(string: raw)
            else {
                throw ShortSourceError.message("Este reel no trajo URL de video.")
            }
            return ResolvedPlayback(url: url, detail: nil)
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    // MARK: - Like y comentarios (solo like/unlike y lectura)

    func markSeen(_ item: ShortItem) async {
        // Sin endpoint de «visto» en PuenteReels.
    }

    @discardableResult
    func setLiked(_ item: ShortItem, liked: Bool) async throws -> Int? {
        do {
            _ = try await bridge.setLiked(id: item.id, liked: liked)
            return nil
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    func setFollowing(_ item: ShortItem, following: Bool) async throws -> Bool {
        guard let userId = item.channelID, !userId.isEmpty else {
            throw ShortSourceError.message("Este reel no trajo el id del autor para poder seguir.")
        }
        do {
            return try await bridge.setFollowing(userId: userId, follow: following)
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    func comments(_ item: ShortItem, cursor: String?) async throws -> ShortCommentsPage {
        let cacheKey = "\(item.id)|\(cursor ?? "")"
        if let cached = commentsCache[cacheKey], cached.expiresAt > Date() {
            return cached.page
        }
        do {
            let response = try await bridge.comments(id: item.id, cursor: cursor)
            let page = ShortCommentsPage(
                comments: response.comments.map(Self.makeComment),
                nextCursor: response.nextCursor,
                disabled: response.disabled ?? false,
                totalCount: response.totalCount ?? item.commentCount
            )
            commentsCache[cacheKey] = CachedComments(
                page: page,
                expiresAt: Date().addingTimeInterval(120)
            )
            return page
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    func postComment(_ item: ShortItem, text: String) async throws -> ShortComment {
        throw ShortSourceError.message("El puente de Instagram no permite publicar comentarios desde la app.")
    }

    func setSaved(_ item: ShortItem, saved: Bool) async throws {
        throw ShortSourceError.message("El puente de Instagram no permite guardar desde la app.")
    }

    func savedPage(cursor: String?) async throws -> ShortPage {
        throw ShortSourceError.message("El puente de Instagram no tiene guardados.")
    }

    static func makeItem(_ media: BridgeFeedItem) -> ShortItem {
        let caption = (media.caption ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = media.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let channelName = displayName.isEmpty ? media.author.username : displayName
        return ShortItem(
            id: media.id,
            title: caption,
            channelID: media.author.id ?? media.author.username,
            channelName: channelName,
            channelHandle: media.author.username,
            channelAvatarURL: media.author.avatarUrl.flatMap(URL.init(string:)),
            thumbnailURL: media.coverUrl.flatMap(URL.init(string:)),
            likeCount: media.likeCount,
            commentCount: media.commentCount,
            liked: media.liked ?? false,
            publishedAt: parseISO(media.publishedAt),
            following: media.author.following,
            duration: media.durationSeconds,
            directVideoURL: media.videoUrl.flatMap(URL.init(string:)),
            shareURL: media.permalink.flatMap(URL.init(string:))
        )
    }

    static func makeComment(_ comment: BridgeComment) -> ShortComment {
        let display = comment.user.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let authorName = display.isEmpty ? comment.user.username : display
        return ShortComment(
            id: comment.id,
            authorName: authorName,
            authorAvatarURL: comment.user.avatarUrl.flatMap(URL.init(string:)),
            text: comment.text,
            likeCount: comment.likeCount,
            publishedText: relativeText(fromISO: comment.createdAt),
            isPinned: comment.isPinned ?? false
        )
    }

    private static func relativeText(fromISO raw: String?) -> String? {
        guard let raw, let date = parseISO(raw) else { return nil }
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .abbreviated
        return relative.localizedString(for: date, relativeTo: Date())
    }

    private static func parseISO(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}
