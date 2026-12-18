import Foundation

/// Fuente YouTube, compuesta de los DOS servidores de la casa,
/// cada uno en lo que de verdad es bueno (evaluación completa en el
/// README, 2026-12-18):
///
/// - **El feed «Para ti» es de TubeHaus** (CT 219): su
///   `GET /api/p/yt/shorts/next` es un motor de Shorts dedicado —
///   pools de candidatos puntuados por un perfil que aprende en el
///   servidor — mientras que sousvide no tiene feed de shorts: el
///   suyo saldría de filtrar el feed mixto de inicio. Si TubeHaus
///   no está vinculado o falla, el feed cae a ese filtro de
///   sousvide y la app sigue funcionando.
/// - **Ver, comentar, «me gusta» y suscribirse es de sousvide**
///   (CT 224): su documento de watch trae el HLS adaptable completo
///   (TubeHaus solo ofrece a un AVPlayer el MP4 progresivo de
///   ≤720p; su ruta buena es DASH, que AVPlayer no reproduce), los
///   comentarios, el rating persistido y las suscripciones.
/// - La señal de visionado va a TubeHaus (`/yt/shorts/sig`) para
///   que su feed aprenda, igual que hace su reproductor web. Es un
///   sistema de recomendación local, no un «me gusta» de YouTube,
///   y así se documenta.
final class YouTubeShortsSource: ShortSource {
    let id = "youtube"
    let displayName = "YouTube"
    let canPostComments = false

    private let client: APIClient
    private let tubehaus = TubeHausClient()

    /// Ids ya enseñados en esta sesión (el `skip` de TubeHaus) y la
    /// semilla: el último short terminado o con «me gusta», del que
    /// TubeHaus saca su secuencia de siguientes.
    private var shownIDs: [String] = []
    private var seedID: String?

    init(client: APIClient) {
        self.client = client
    }

    var tubehausClient: TubeHausClient { tubehaus }

    func availability() async -> SourceAvailability {
        // La puerta de entrada es la sesión de sousvide de la app.
        .ready
    }

    // MARK: - Feed

    func feedPage(cursor: String?) async throws -> ShortPage {
        // TubeHaus primero: si está vinculado y responde, su motor
        // de Shorts manda. Cualquier fallo cae a sousvide.
        if await tubehaus.hasToken {
            if let page = try? await tubehausFeedPage() {
                return page
            }
        }
        let response = try await client.feed()
        let shorts = response.items.map(\.video).filter { $0.type == "short" }
        return ShortPage(items: shorts.map(Self.makeItem), nextCursor: nil)
    }

    private func tubehausFeedPage() async throws -> ShortPage {
        let items = try await tubehaus.shortsNext(amount: 12, seed: seedID, skip: shownIDs)
        let shorts = items.map(Self.makeTubeHausItem)
        shownIDs.append(contentsOf: shorts.map(\.id))
        if shownIDs.count > 400 { shownIDs.removeFirst(shownIDs.count - 400) }
        // Sin cursor: la paginación es «otra tanda con el skip
        // actualizado»; la marca no vacía mantiene pidiendo al modelo.
        return ShortPage(items: shorts, nextCursor: shorts.isEmpty ? nil : "th")
    }

    func followingPage(cursor: String?) async throws -> ShortPage {
        let response = try await client.subscriptionsFeed(cursor: cursor)
        let shorts = response.items.filter { $0.type == "short" }
        return ShortPage(items: shorts.map(Self.makeItem), nextCursor: response.nextCursor)
    }

    /// Búsqueda de shorts (la usa la pestaña Buscar; es de
    /// sousvide). Se pide con el filtro `type=short` que la
    /// referencia de la API documenta y ADEMÁS se filtra en cliente
    /// por clase/tipo: si el servidor ignorara el parámetro, la
    /// lista sigue saliendo solo de shorts. Si el servidor lo
    /// rechazara con un error, se reintenta sin él.
    func searchPage(query: String, cursor: String?) async throws -> ShortPage {
        let response: SearchResponse
        do {
            response = try await client.search(query: query, cursor: cursor, type: "short")
        } catch {
            response = try await client.search(query: query, cursor: cursor)
        }
        let cards = response.items.compactMap { item -> VideoCard? in
            guard item.kind == "shorts" || item.item.type == "short" else { return nil }
            return item.item.asCard
        }
        return ShortPage(items: cards.map(Self.makeItem), nextCursor: response.nextCursor)
    }

    // MARK: - Reproducción (sousvide)

    func resolvePlayback(_ item: ShortItem) async throws -> ResolvedPlayback {
        var detail: ShortDetail?
        var progressiveFallback: URL?
        let baseURL = await client.baseURL

        func absolute(_ raw: String) -> URL? {
            URL(string: raw, relativeTo: baseURL)?.absoluteURL
        }
        /// Revisa un documento: aprende el detalle y devuelve la
        /// primera URL que AVPlayer puede sonar, si la trae.
        func consider(_ doc: WatchDocument) -> URL? {
            if let counts = doc.counts {
                detail = ShortDetail(
                    likeCount: counts.likes,
                    dislikeCount: counts.dislikes,
                    liked: doc.viewer.map { $0.rating == 1 },
                    following: doc.viewer?.subscribed,
                    channelAvatarURL: doc.channel?.avatarUrl.flatMap(URL.init(string:)),
                    channelHandle: doc.channel?.handle
                )
            } else if let viewer = doc.viewer {
                detail = ShortDetail(
                    likeCount: nil, dislikeCount: nil,
                    liked: viewer.rating == 1, following: viewer.subscribed,
                    channelAvatarURL: doc.channel?.avatarUrl.flatMap(URL.init(string:)),
                    channelHandle: doc.channel?.handle
                )
            }
            if let progressive = doc.playback?.progressive?.url {
                progressiveFallback = absolute(progressive)
            }
            if let airplay = doc.playback?.airplay?.url, let url = absolute(airplay) {
                return url
            }
            if let manifest = doc.playback?.manifest,
               manifest.kind == "url", manifest.format == "hls",
               let raw = manifest.url, let url = absolute(raw) {
                return url
            }
            return nil
        }

        let document = try await client.watch(id: item.id)
        if let url = consider(document) {
            return ResolvedPlayback(url: url, detail: detail)
        }
        // Peldaños de re-resolución, como en la hermana: primero
        // sobre HLS y luego sobre SABR (cuyo documento el servidor
        // mezcla con un intento directo nuevo y puede traer el
        // airplay/HLS que faltaba).
        if let doc = try? await client.watchPlayback(id: item.id, protocol: "hls"),
           let url = consider(doc) {
            return ResolvedPlayback(url: url, detail: detail)
        }
        if let doc = try? await client.watchPlayback(id: item.id, protocol: "sabr"),
           let url = consider(doc) {
            return ResolvedPlayback(url: url, detail: detail)
        }
        if let progressiveFallback {
            return ResolvedPlayback(url: progressiveFallback, detail: detail)
        }
        throw ShortSourceError.message("Este short no trajo ninguna fuente reproducible.")
    }

    // MARK: - Señales y acciones

    func markSeen(_ item: ShortItem) async {
        // `played: true`: sousvide lo anota en su historial (HL),
        // igual que hace la app hermana al abrir un video. Sin
        // progreso: un short se ve en bucle y una posición no
        // significa nada aquí.
        _ = try? await client.patchWatch(id: item.id, body: WatchPatchBody(played: true))
    }

    /// Al dejar un short: la señal de visionado de TubeHaus (si
    /// está vinculado), con los segundos vistos y el «me gusta»
    /// final. Si lo terminó o le gustó, queda como semilla de la
    /// siguiente tanda, como hace su reproductor web.
    func reportViewing(_ item: ShortItem, watchedSeconds: Double) async {
        let length = item.duration ?? 0
        if item.liked || (length > 0 && watchedSeconds >= 0.8 * length) {
            seedID = item.id
        }
        guard await tubehaus.hasToken else { return }
        await tubehaus.sendSignal(TubeHausClient.SignalBody(
            id: item.id,
            authorId: item.channelID,
            author: item.channelName,
            title: item.title,
            keywords: item.keywords,
            watched: watchedSeconds,
            len: Int(length.rounded()),
            liked: item.liked,
            disliked: false
        ))
    }

    @discardableResult
    func setLiked(_ item: ShortItem, liked: Bool) async throws -> Int? {
        _ = try await client.patchWatch(
            id: item.id, body: WatchPatchBody(rating: liked ? 1 : 0)
        )
        // El PATCH responde el `viewer`, no los conteos: la interfaz
        // mantiene su ±1 optimista.
        return nil
    }

    func setFollowing(_ item: ShortItem, following: Bool) async throws -> Bool {
        guard let channelID = item.channelID else { throw ShortSourceError.unsupported }
        if following {
            _ = try await client.subscribe(channelId: channelID)
        } else {
            await client.unsubscribe(channelId: channelID)
        }
        return following
    }

    func comments(_ item: ShortItem, cursor: String?) async throws -> ShortCommentsPage {
        let response = try await client.comments(videoId: item.id, cursor: cursor)
        return ShortCommentsPage(
            comments: response.comments.map {
                ShortComment(
                    id: $0.id,
                    authorName: $0.author.name,
                    authorAvatarURL: $0.author.avatarUrl.flatMap(URL.init(string:)),
                    text: $0.text,
                    likeCount: $0.likeCount,
                    publishedText: $0.publishedText,
                    isPinned: $0.isPinned ?? false
                )
            },
            nextCursor: response.nextCursor,
            disabled: response.commentsDisabled,
            totalCount: response.commentCount
        )
    }

    func postComment(_ item: ShortItem, text: String) async throws -> ShortComment {
        // No existe endpoint en sousvide: su ruta de comentarios
        // solo exporta GET y su documentación lo dice tal cual.
        throw ShortSourceError.unsupported
    }

    // MARK: - Mapeos

    static func makeItem(_ card: VideoCard) -> ShortItem {
        ShortItem(
            id: card.id,
            title: card.title,
            channelID: card.channel.id,
            channelName: card.channel.displayName,
            channelHandle: card.channel.handle,
            channelAvatarURL: card.channel.avatarUrl.flatMap(URL.init(string:)),
            thumbnailURL: card.thumbnailUrl.flatMap(URL.init(string:)),
            likeCount: nil,
            commentCount: nil,
            duration: card.duration,
            directVideoURL: nil,
            shareURL: URL(string: "https://www.youtube.com/shorts/\(card.id)")
        )
    }

    static func makeTubeHausItem(_ item: TubeHausClient.ShortsNextResponse.Item) -> ShortItem {
        ShortItem(
            id: item.id,
            title: item.title ?? "",
            channelID: item.authorId,
            channelName: item.author ?? "",
            channelHandle: nil,
            channelAvatarURL: nil,
            thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(item.id)/hqdefault.jpg"),
            likeCount: nil,
            commentCount: nil,
            duration: item.len.map(Double.init),
            keywords: item.tags ?? [],
            directVideoURL: nil,
            shareURL: URL(string: "https://www.youtube.com/shorts/\(item.id)")
        )
    }
}
