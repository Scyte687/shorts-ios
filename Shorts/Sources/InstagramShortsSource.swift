import Foundation

/// Fuente Instagram: los Reels de la cuenta secundaria de consumo
/// (`urbano.mensulas0k`) a través del puente del CT 225
/// (`ig-bridge`, instagrapi sobre la API privada, sesión persistida
/// en el CT, salida por la IP de la casa).
///
/// Lo que la API privada sostiene de verdad (verificado el
/// 2026-12-18 por introspección del instagrapi 3.2.26 instalado en
/// el CT, no de memoria):
///
/// - Feed de reels: `Client.reels(amount, last_media_pk)`;
///   «Siguiendo»: `Client.friends_reels(...)` (reels de cuentas
///   seguidas). El puente los expone como /feed?scope=timeline|friends.
/// - Me gusta persistente: `media_like` / `media_unlike`.
/// - Comentarios: lectura con `media_comments_chunk` y PUBLICACIÓN
///   con `media_comment` — aquí sí existe, al contrario que en
///   sousvide; `canPostComments` sigue lo que el puente declare en
///   /status, no una suposición.
/// - Seguir/dejar de seguir: `user_follow` / `user_unfollow`, con el
///   estado confirmado tras la acción con `user_friendship_v1`.
/// - «Visto»: `clip_seen`, silencioso como en la app real.
///
/// La fuente se activa sola cuando el puente responde que su
/// sesión está lista; sin sesión (o con checkpoint pendiente)
/// `availability()` devuelve el estado tal cual, sin reintentos.
final class InstagramShortsSource: ShortSource {
    let id = "instagram"
    let displayName = "Instagram"

    private let bridge = BridgeClient()
    private(set) var canPostComments = false

    func availability() async -> SourceAvailability {
        do {
            let status = try await bridge.status()
            canPostComments = status.capabilities.commentsPost
            switch status.state {
            case "ready":
                return .ready
            case "no_session":
                return .unavailable(
                    "El puente de Instagram aún no tiene sesión. Falta el login de un solo uso en el CT del puente (igbridge, 10.5.6.239)."
                )
            case "checkpoint":
                return .unavailable(
                    "Meta está pidiendo un código de verificación en la cuenta secundaria. Hay que completar el login del puente con ese código."
                )
            case "session_expired":
                return .unavailable(
                    "La sesión de Instagram del puente caducó. Hay que repetir el login de un solo uso."
                )
            default:
                return .unavailable(status.detail ?? "El puente no está listo (\(status.state)).")
            }
        } catch {
            return .unavailable((error as? BridgeError)?.userMessage ?? error.localizedDescription)
        }
    }

    func feedPage(cursor: String?) async throws -> ShortPage {
        try await page(scope: "timeline", cursor: cursor)
    }

    func followingPage(cursor: String?) async throws -> ShortPage {
        try await page(scope: "friends", cursor: cursor)
    }

    private func page(scope: String, cursor: String?) async throws -> ShortPage {
        do {
            let response = try await bridge.feed(scope: scope, cursor: cursor)
            return ShortPage(items: response.items.map(Self.makeItem), nextCursor: response.nextCursor)
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    func resolvePlayback(_ item: ShortItem) async throws -> ResolvedPlayback {
        // El feed ya trae la URL del MP4 (CDN de Meta). Si caducó,
        // el puente la refresca con media_info.
        if let direct = item.directVideoURL {
            return ResolvedPlayback(url: direct, detail: nil)
        }
        do {
            let media = try await bridge.media(id: item.id)
            guard let raw = media.videoUrl, let url = URL(string: raw) else {
                throw ShortSourceError.message("Este reel no trajo URL de video.")
            }
            return ResolvedPlayback(url: url, detail: nil)
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    func markSeen(_ item: ShortItem) async {
        await bridge.markSeen(ids: [item.id])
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
        guard let userID = item.channelID else { throw ShortSourceError.unsupported }
        do {
            return try await bridge.setFollowing(userId: userID, follow: following)
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    func comments(_ item: ShortItem, cursor: String?) async throws -> ShortCommentsPage {
        do {
            let response = try await bridge.comments(id: item.id, cursor: cursor)
            return ShortCommentsPage(
                comments: response.comments.map(Self.makeComment),
                nextCursor: response.nextCursor,
                disabled: false,
                totalCount: item.commentCount
            )
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    func postComment(_ item: ShortItem, text: String) async throws -> ShortComment {
        do {
            let comment = try await bridge.postComment(id: item.id, text: text)
            return Self.makeComment(comment)
        } catch let error as BridgeError {
            throw ShortSourceError.message(error.userMessage)
        }
    }

    static func makeItem(_ media: BridgeMedia) -> ShortItem {
        let caption = (media.caption ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return ShortItem(
            id: media.id,
            title: caption,
            channelID: media.user.id,
            channelName: media.user.fullName?.isEmpty == false ? media.user.fullName! : media.user.username,
            channelHandle: media.user.username,
            channelAvatarURL: media.user.avatarUrl.flatMap(URL.init(string:)),
            thumbnailURL: media.thumbnailUrl.flatMap(URL.init(string:)),
            likeCount: media.likeCount,
            commentCount: media.commentCount,
            liked: media.hasLiked ?? false,
            following: nil,
            duration: media.duration,
            directVideoURL: media.videoUrl.flatMap(URL.init(string:)),
            shareURL: media.code.map { URL(string: "https://www.instagram.com/reel/\($0)/")! }
        )
    }

    static func makeComment(_ comment: BridgeComment) -> ShortComment {
        ShortComment(
            id: comment.id,
            authorName: comment.user.username,
            authorAvatarURL: comment.user.avatarUrl.flatMap(URL.init(string:)),
            text: comment.text,
            likeCount: comment.likeCount,
            publishedText: relativeText(fromISO: comment.createdAt)
        )
    }

    private static func relativeText(fromISO raw: String?) -> String? {
        guard let raw else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        guard let date else { return nil }
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .abbreviated
        return relative.localizedString(for: date, relativeTo: Date())
    }
}
