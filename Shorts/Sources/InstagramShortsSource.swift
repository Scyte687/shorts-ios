import Foundation

/// Fuente Instagram: los Reels de la cuenta secundaria de consumo a
/// través de **PuenteReels** (CT 232, `igpuente`, 10.5.6.244:8787),
/// el servicio de SOLO LECTURA que lee el feed GraphQL del cliente
/// web con las cookies capturadas a mano en el CT, sale por proxy y
/// sirve una caché local que se refresca 2–4 veces al día.
///
/// Esta fuente no habla con Instagram ni conoce sus tokens: solo lee
/// `GET /feed` del puente con su Bearer token. El contrato del feed
/// es `schema_version: 1` con `items[]` que ya traen `video_url`
/// reproducible, portada, autor, texto, permalink, duración y fecha.
/// No hay endpoints de like, guardar, comentarios ni seguir: el
/// puente es de solo lectura por diseño, así que la interfaz oculta
/// esas acciones en esta fuente (`supportsLikes` etc. = false).
final class InstagramShortsSource: ShortSource {
    let id = "instagram"
    let displayName = "Instagram"
    let canPostComments = false
    let supportsLikes = false
    let supportsComments = false
    let supportsFollow = false
    let supportsSaving = false

    private let bridge = BridgeClient()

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
        try await page()
    }

    func followingPage(cursor: String?) async throws -> ShortPage {
        // El feed del puente ya es el feed de Reels de la cuenta
        // secundaria (cuentas seguidas + recomendaciones). La
        // pestaña «Siguiendo» muestra ese mismo feed.
        try await page()
    }

    func feedPage(cursor: String?, fresh: Bool) async throws -> ShortPage {
        // El puente sirve su caché local; la app no dispara
        // recolecciones a Instagram. `fresh` no cambia nada.
        try await page()
    }

    func followingPage(cursor: String?, fresh: Bool) async throws -> ShortPage {
        try await page()
    }

    private func page() async throws -> ShortPage {
        do {
            let response = try await bridge.feed()
            return ShortPage(
                items: response.items.map(Self.makeItem),
                nextCursor: nil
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

    // MARK: - Acciones no soportadas (puente de solo lectura)

    func markSeen(_ item: ShortItem) async {
        // Sin endpoint de «visto» en PuenteReels.
    }

    @discardableResult
    func setLiked(_ item: ShortItem, liked: Bool) async throws -> Int? {
        throw ShortSourceError.message("El puente de Instagram es de solo lectura.")
    }

    func setFollowing(_ item: ShortItem, following: Bool) async throws -> Bool {
        throw ShortSourceError.message("El puente de Instagram es de solo lectura.")
    }

    func comments(_ item: ShortItem, cursor: String?) async throws -> ShortCommentsPage {
        ShortCommentsPage(comments: [], nextCursor: nil, disabled: true, totalCount: nil)
    }

    func postComment(_ item: ShortItem, text: String) async throws -> ShortComment {
        throw ShortSourceError.message("El puente de Instagram es de solo lectura.")
    }

    func setSaved(_ item: ShortItem, saved: Bool) async throws {
        throw ShortSourceError.message("El puente de Instagram es de solo lectura.")
    }

    func savedPage(cursor: String?) async throws -> ShortPage {
        throw ShortSourceError.message("El puente de Instagram es de solo lectura.")
    }

    static func makeItem(_ media: BridgeFeedItem) -> ShortItem {
        let caption = (media.caption ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = media.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let channelName = displayName.isEmpty ? media.author.username : displayName
        return ShortItem(
            id: media.id,
            title: caption,
            channelID: media.author.username,
            channelName: channelName,
            channelHandle: media.author.username,
            channelAvatarURL: nil,
            thumbnailURL: media.coverUrl.flatMap(URL.init(string:)),
            likeCount: nil,
            commentCount: nil,
            liked: false,
            publishedAt: parseISO(media.publishedAt),
            following: nil,
            duration: media.durationSeconds,
            directVideoURL: media.videoUrl.flatMap(URL.init(string:)),
            shareURL: media.permalink.flatMap(URL.init(string:))
        )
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
