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
/// - **Ver es de TubeHaus (v0.1.6)**: su
///   `GET /api/p/hls/<id>.m3u8` es un HLS nativo para AVPlayer
///   (H.264/AAC, 360p–1080p, audio original + doblajes en el
///   manifiesto maestro) y el servidor resuelve sus segmentos
///   SABR por dentro, transparente para la app. Medido en el
///   servidor (2026-12-18): de 60 shorts, sousvide solo
///   reproduce el 12 % — su youtubei.js devuelve «No playable
///   direct formats (SABR or DRM)» en el resto — y TubeHaus el
///   98 % de los mismos vídeos. La escalera de sousvide queda
///   como RESPALDO por vídeo (peldaños 1+): entre ambos, ~99 %.
/// - **Comentar, «me gusta», suscribirse y GUARDAR es de
///   sousvide** (CT 224): su documento de watch trae además el
///   detalle del espectador (conteos, rating, avatar y @ del
///   canal), los comentarios, el rating persistido, las
///   suscripciones y la biblioteca de playlists — el guardado
///   es su lista «Ver más tarde» (`kind == watch_later`).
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
    /// La lista propia de canales del «Siguiendo» (v0.1.5): la
    /// resuelve `ChannelListClient` (red → su caché → nil).
    private let channelList = ChannelListClient()

    /// Ids ya enseñados (el `skip` de TubeHaus) y la semilla (el
    /// último short terminado o con «me gusta»). Su motor SOLO
    /// excluye los que la app le pasa en `skip` o los que traen
    /// señal `sig` registrada en su tabla `seen` (30 días) — y las
    /// señales llegan cuando la app las manda. En v0.1.0 todo
    /// vivía en memoria: al reabrir la app, el skip volvía a cero
    /// y el motor repetía su cabeza. Ahora AMBOS persisten en
    /// UserDefaults entre sesiones (últimos ~300 ids).
    private var shownIDs: [String] = []
    private var seedID: String?

    private static let shownKey = "tubehausShownIDs.v1"
    private static let seedKey = "tubehausSeedID.v1"

    init(client: APIClient) {
        self.client = client
        self.shownIDs = UserDefaults.standard.stringArray(forKey: Self.shownKey) ?? []
        self.seedID = UserDefaults.standard.string(forKey: Self.seedKey)
    }

    var tubehausClient: TubeHausClient { tubehaus }

    private func persistShown() {
        UserDefaults.standard.set(Array(shownIDs.suffix(300)), forKey: Self.shownKey)
    }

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
        return ShortPage(items: await markSaved(Self.reorderByAffinity(shorts.map(Self.makeItem))), nextCursor: nil)
    }

    /// El reorden por afinidad del «Para ti» (v0.1.9): cada
    /// página de candidatos se reordena por la puntuación
    /// COMBINADA (canal + temas acotados) de forma ESTABLE —
    /// suben los de afinidad positiva, bajan los de negativa —
    /// SIN descartar ningún vídeo. Sin señales, todas las
    /// puntuaciones son la semilla o 0 y el orden del motor
    /// se respeta entre iguales.
    static func reorderByAffinity(_ items: [ShortItem]) -> [ShortItem] {
        let store = AffinityStore.shared
        return items
            .map { (item: $0, score: store.combinedScore(
                channelID: $0.channelID,
                topics: TopicExtractor.topics(fromTitle: $0.title, keywords: $0.keywords)
            )) }
            .sorted { $0.score > $1.score }
            .map(\.item)
    }

    private func tubehausFeedPage() async throws -> ShortPage {
        let items = try await tubehaus.shortsNext(amount: 12, seed: seedID, skip: shownIDs)
        let shorts = Self.reorderByAffinity(items.map(Self.makeTubeHausItem))
        shownIDs.append(contentsOf: shorts.map(\.id))
        if shownIDs.count > 400 { shownIDs.removeFirst(shownIDs.count - 400) }
        persistShown()
        // Sin cursor: la paginación es «otra tanda con el skip
        // actualizado»; la marca no vacía mantiene pidiendo al modelo.
        return ShortPage(items: await markSaved(shorts), nextCursor: shorts.isEmpty ? nil : "th")
    }

    // MARK: - Siguiendo (agregado por canal)

    /// El «Siguiendo» NO puede salir del feed de suscripciones de
    /// sousvide: su `subscriptionTabQuery("latest")` consulta
    /// `types: ["video"]` SOLAMENTE (visto en el código del
    /// servidor, CT 224), así que ese feed jamás trae un short y
    /// el filtro de v0.1.0 lo dejaba vacío por construcción. Lo
    /// que sí existe: la lista de canales (`GET /api/subscriptions`)
    /// y la pestaña de shorts de cada canal
    /// (`GET /api/channels/:id/shorts`). El «Siguiendo» agrega
    /// ambas con cursores por canal y un cursor propio opaco
    /// para el modelo, y desde v0.1.7 la mezcla es una ROTACIÓN
    /// real (ver `followingPage`): rebanadas cortas por canal
    /// servidas intercaladas, nunca el estante entero de un
    /// canal de golpe (así era hasta v0.1.6 — tanda de 6 canales
    /// y «mezcla por fecha» — y en la práctica la pestaña
    /// enseñaba un solo creador durante decenas de shorts).
    ///
    /// **La lista de canales (v0.1.5):** ya no sale por defecto
    /// de las suscripciones de sousvide, sino de la lista PROPIA
    /// de la casa — el cruce cuentas de Instagram → canales de
    /// YouTube, puntuado y servido como JSON estático por el
    /// servidor (`shortsdata.myhosts.work`, ver
    /// `ChannelListClient`). Esa lista manda porque refleja a
    /// quién sigue Enrique de verdad en su consumo de cortos,
    /// no solo a qué canales está suscrito en YouTube.
    /// `ChannelListClient` la resuelve red → caché persistente;
    /// si no hay ni red útil ni caché, la resolución devuelve
    /// nil y aquí se cae al RESPALDO de siempre: los ids de
    /// `client.subscriptions()`, propagando su error si eso
    /// también falla. Ojo al reparto: la lista propia solo
    /// decide QUÉ canales se agregan; no se escribe nada en
    /// sousvide con ella. (La reproducción es de TubeHaus
    /// desde v0.1.6, con la escalera de sousvide de respaldo;
    /// sousvide sigue siendo la cuenta de «me gusta», guardar
    /// y comentarios.)
    private var followingChannelIDs: [String]?
    private var channelCursors: [String: String] = [:]
    private var channelsDone: Set<String> = []
    /// Cola por canal: lo ya descargado de su estante y aún no
    /// servido. El estante entero vive aquí, pero se sirve a
    /// rebanadas (v0.1.7).
    private var channelQueues: [String: [ShortItem]] = [:]
    /// El siguiente canal a visitar: la rotación CONTINÚA donde
    /// quedó entre páginas, no vuelve al principio de la lista
    /// en cada página (si volviera, solo se verían los primeros
    /// canales, que era el fallo de v0.1.6 disfrazado).
    private var followingScanIndex = 0
    /// El canal del último short servido, también entre páginas:
    /// es la mitad de la regla de no-consecutivos.
    private var followingLastChannelID: String?
    private var followingSeen: Set<String> = []
    /// Vuelta de barrido en curso (v0.1.9): sube cada vez que
    /// el barrido da la vuelta a la lista entera. Es el reloj
    /// de la modulación por afinidad: los canales de afinidad
    /// baja solo son elegibles una de cada 3 vueltas, y los de
    /// muy baja una de cada 6 (desfasados por su posición en
    /// la lista, para que no salgan todos a la vez).
    private var followingSweepRound = 0

    /// La mezcla de v0.1.7, en números: rebanada de 4 shorts por
    /// canal y visita, página de 24 (seis canales por página si
    /// todos dan su rebanada entera) y descargas en tandas
    /// paralelas de 6 canales, como hasta ahora — la primera
    /// pantalla pide UNA tanda, igual que en v0.1.6.
    private static let followingSliceSize = 4
    private static let followingPageSize = 24
    private static let followingBatchSize = 6
    private static let followingMaxBatchesPerPage = 40

    /// El «Siguiendo» con mezcla real (v0.1.7):
    ///
    /// - **Rotación por la lista entera**: un índice de barrido
    ///   persistente recorre los canales EN EL ORDEN DE LA LISTA
    ///   y sigue donde quedó al pasar de página; al llegar al
    ///   final da la vuelta y sirve la siguiente rebanada de cada
    ///   canal (de su cola, o de la siguiente página de su
    ///   estante vía su cursor: así se profundiza al deslizar).
    /// - **Rebanadas cortas**: de cada canal se sirven como
    ///   máximo `followingSliceSize` shorts por visita; el resto
    ///   de su estante queda en su cola, sin bloquear a nadie.
    /// - **Intercalado 1 a 1 y regla dura**: dentro de una visita
    ///   los shorts salen rotando canal a canal (A, B, C, A, B…)
    ///   y el selector salta siempre al siguiente canal distinto
    ///   del último servido — dentro de la página y entre
    ///   páginas. Solo se sirven dos del mismo creador seguidos
    ///   cuando NO queda ningún otro canal con algo que servir.
    /// - **Sin repetidos en la sesión**: todo lo descargado pasa
    ///   por `followingSeen` al entrar en la cola de su canal.
    /// - **Carga acotada**: un canal solo se descarga cuando su
    ///   cola está vacía y le toca visita, en tandas paralelas
    ///   de `followingBatchSize`; nada de precargar la lista.
    func followingPage(cursor: String?) async throws -> ShortPage {
        if cursor == nil || followingChannelIDs == nil {
            // Carga fresca: la lista propia primero (red o su
            // caché); solo si no resuelve nada, el respaldo de
            // las suscripciones de sousvide, con su error
            // propagado tal cual si también falla.
            // La semilla de afinidad (v0.1.9): el `puntaje`
            // de esta misma lista siembra la afinidad de
            // canales (una sola vez; ver AffinityStore).
            await channelList.resolveChannelSeed()
            if let ids = await channelList.resolveChannelIDs() {
                followingChannelIDs = ids
            } else {
                followingChannelIDs = try await client.subscriptions().map(\.id)
            }
            channelCursors = [:]
            channelsDone = []
            channelQueues = [:]
            followingScanIndex = 0
            followingSweepRound = 0
            followingLastChannelID = nil
            followingSeen = []
        }
        let channelIDs = followingChannelIDs ?? []
        var pageItems: [ShortItem] = []
        var batches = 0
        var stalledRounds = 0
        var affinityFallbackUsed = false
        while pageItems.count < Self.followingPageSize,
              batches < Self.followingMaxBatchesPerPage,
              stalledRounds < 3 {
            var group = collectFollowingGroup(channelIDs: channelIDs)
            if group.isEmpty, pageItems.isEmpty, !affinityFallbackUsed {
                // La modulación por afinidad dejó la vuelta sin
                // ningún canal elegible (p. ej. queda UN canal
                // de afinidad muy baja en su vuelta de silencio):
                // se sirve sin modular antes que dejar la
                // pestaña vacía. Una sola vez por página.
                affinityFallbackUsed = true
                group = collectFollowingGroup(channelIDs: channelIDs, ignoreAffinity: true)
            }
            if group.isEmpty { break }
            // Descargar solo los canales del grupo con la cola
            // vacía (los demás ya tienen su rebanada en memoria):
            // una tanda paralela acotada, como hasta ahora.
            let needing = group.filter {
                (channelQueues[$0] ?? []).isEmpty && !channelsDone.contains($0)
            }
            if !needing.isEmpty {
                batches += 1
                await fetchChannelShelves(needing)
            }
            let servedBefore = pageItems.count
            serveFollowingSlices(from: group, into: &pageItems)
            stalledRounds = pageItems.count > servedBefore ? 0 : stalledRounds + 1
        }
        // La excepción de la regla dura: si la página quedó corta
        // y lo ÚNICO que queda por servir en toda la lista es del
        // último canal servido, se sirve de ese canal (dos
        // seguidos del mismo creador solo cuando no hay otro).
        if pageItems.count < Self.followingPageSize,
           let last = followingLastChannelID,
           !(channelQueues[last] ?? []).isEmpty {
            let otherCanServe = channelIDs.contains {
                $0 != last
                    && (!(channelQueues[$0] ?? []).isEmpty || !channelsDone.contains($0))
            }
            if !otherCanServe {
                serveFollowingSlices(from: [last], into: &pageItems, allowSameChannel: true)
            }
        }
        let hasMore = channelQueues.values.contains { !$0.isEmpty }
            || channelIDs.contains { !channelsDone.contains($0) }
        return ShortPage(
            items: await markSaved(pageItems),
            nextCursor: hasMore ? "agg" : nil
        )
    }

    /// El siguiente grupo de canales a visitar, en el orden de la
    /// lista y continuando el barrido donde quedó (con vuelta al
    /// llegar al final). Un canal entra si tiene cola por servir
    /// o estante por descargar; el grupo vacío significa que una
    /// vuelta entera no encontró nada: la lista está agotada.
    private func collectFollowingGroup(channelIDs: [String], ignoreAffinity: Bool = false) -> [String] {
        guard !channelIDs.isEmpty else { return [] }
        var group: [String] = []
        var scanned = 0
        while group.count < Self.followingBatchSize, scanned < channelIDs.count {
            let position = followingScanIndex
            let channelID = channelIDs[position]
            followingScanIndex = (followingScanIndex + 1) % channelIDs.count
            if followingScanIndex == 0 { followingSweepRound += 1 }
            scanned += 1
            if !(channelQueues[channelID] ?? []).isEmpty
                || !channelsDone.contains(channelID) {
                // Modulación por afinidad (v0.1.9): alta y
                // neutra entran en cada vuelta; baja, una de
                // cada 3; muy baja, una de cada 6 — desfasado
                // por la posición del canal en la lista. Sin
                // señales todo es neutro (o semilla) y el
                // barrido es el de v0.1.7.
                if !ignoreAffinity,
                   !Self.affinityEligible(
                       tier: AffinityStore.shared.tier(channelID: channelID),
                       round: followingSweepRound, position: position
                   ) {
                    continue
                }
                group.append(channelID)
            }
        }
        return group
    }

    /// ¿Le toca vuelta a un canal de esta clase en esta
    /// vuelta de barrido? Alta y neutra: siempre. Baja: una
    /// de cada 3. Muy baja: una de cada 6.
    private static func affinityEligible(
        tier: AffinityStore.Tier, round: Int, position: Int
    ) -> Bool {
        switch tier {
        case .high, .neutral:
            return true
        case .low:
            return (round + position) % 3 == 0
        case .veryLow:
            return (round + position) % 6 == 0
        }
    }

    /// La rebanada por visita según la afinidad del canal
    /// (v0.1.9): alta 4, neutra 4 (como en v0.1.7), baja 2 y
    /// muy baja 1.
    private static func sliceSize(for channelID: String) -> Int {
        switch AffinityStore.shared.tier(channelID: channelID) {
        case .high, .neutral: return followingSliceSize
        case .low: return 2
        case .veryLow: return 1
        }
    }

    /// Descarga la siguiente página del estante de shorts de cada
    /// canal de la tanda (en paralelo) y la encola en su cola,
    /// deduplicada contra todo lo servido o encolado en la
    /// sesión. Un canal que falla se da por agotado y no bloquea
    /// al resto; un estante sin nada nuevo y sin cursor que
    /// avance también.
    private func fetchChannelShelves(_ batch: [String]) async {
        let client = self.client
        let cursors = channelCursors
        let results = await withTaskGroup(
            of: (String, SearchResponse?).self
        ) { group -> [(String, SearchResponse?)] in
            for channelID in batch {
                group.addTask {
                    let response = try? await client.channelTab(
                        id: channelID, tab: "shorts", cursor: cursors[channelID]
                    )
                    return (channelID, response)
                }
            }
            var collected: [(String, SearchResponse?)] = []
            for await result in group { collected.append(result) }
            return collected
        }
        for (channelID, response) in results {
            guard let response else {
                // Un canal que falla (404, privado…) se da por
                // agotado y no bloquea al resto.
                channelsDone.insert(channelID)
                continue
            }
            let previousCursor = channelCursors[channelID]
            if let next = response.nextCursor {
                channelCursors[channelID] = next
            } else {
                channelsDone.insert(channelID)
            }
            var newItems: [ShortItem] = []
            for entry in response.items {
                guard entry.kind == "shorts" || entry.item.type == "short" else { continue }
                guard let card = entry.item.asCard else { continue }
                let item = Self.makeItem(card)
                if followingSeen.insert(item.id).inserted {
                    newItems.append(item)
                }
            }
            if !newItems.isEmpty {
                // Reorden intra-cola por temas (v0.1.9): dentro
                // del estante de ESTE canal, primero los vídeos
                // cuyos temas gustan (estable). La rotación
                // entre canales y la regla de no-consecutivos
                // no se tocan: esto solo ordena la cola propia.
                let store = AffinityStore.shared
                let ordered = newItems
                    .map { (item: $0, score: store.topicsScore(
                        TopicExtractor.topics(fromTitle: $0.title, keywords: $0.keywords)
                    )) }
                    .sorted { $0.score > $1.score }
                    .map(\.item)
                channelQueues[channelID, default: []].append(contentsOf: ordered)
            } else if response.nextCursor == nil || response.nextCursor == previousCursor {
                channelsDone.insert(channelID)
            }
        }
    }

    /// Sirve las rebanadas de un grupo de canales en la página,
    /// intercaladas de uno en uno: tras cada short, el selector
    /// avanza al siguiente canal del grupo (en círculo) y elige
    /// el primero que aún tenga rebanada y cola Y sea distinto
    /// del último servido. Si todos los candidatos que quedan en
    /// el grupo son del último canal, la visita se corta aquí y
    /// el resto de la página lo llenan los siguientes grupos —
    /// la excepción (servir seguidos del mismo) solo la hace
    /// `followingPage` cuando no queda otro canal en la lista,
    /// con `allowSameChannel`.
    private func serveFollowingSlices(
        from group: [String], into pageItems: inout [ShortItem], allowSameChannel: Bool = false
    ) {
        var servedPerChannel: [String: Int] = [:]
        var picker = 0
        while pageItems.count < Self.followingPageSize, !group.isEmpty {
            // Exploración (v0.1.9): ~20 % de los huecos de la
            // página (uno de cada cinco) se sirve prefiriendo
            // un canal NEUTRO o sin datos del grupo, para que
            // los canales nuevos puedan ganarse su sitio
            // aunque los de afinidad alta dominen la mezcla.
            // Si no hay ninguno disponible, el hueco se sirve
            // con la rotación normal.
            let explorationSlot = pageItems.count % 5 == 4
            var chosenIndex: Int?
            for pass in 0..<(explorationSlot ? 2 : 1) {
                for offset in 0..<group.count {
                    let index = (picker + offset) % group.count
                    let channelID = group[index]
                    guard (servedPerChannel[channelID] ?? 0) < Self.sliceSize(for: channelID),
                          !(channelQueues[channelID] ?? []).isEmpty
                    else { continue }
                    if pass == 0, explorationSlot,
                       AffinityStore.shared.tier(channelID: channelID) != .neutral {
                        continue
                    }
                    if allowSameChannel || channelID != followingLastChannelID {
                        chosenIndex = index
                        break
                    }
                }
                if chosenIndex != nil { break }
            }
            guard let index = chosenIndex else { break }
            let channelID = group[index]
            let item = channelQueues[channelID]!.removeFirst()
            if channelQueues[channelID]!.isEmpty {
                channelQueues[channelID] = nil
            }
            pageItems.append(item)
            followingLastChannelID = channelID
            servedPerChannel[channelID, default: 0] += 1
            picker = (index + 1) % group.count
        }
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
        } catch let error as SousVideError {
            // Ante el límite transitorio de YouTube sobre
            // sousvide (429/RATE_LIMITED) NO se reintenta sin
            // filtro: sería martillar a un servidor ya
            // limitado y taparía el aviso. El error sube tal
            // cual y la cuadrícula enseña su mensaje en
            // español con su botón de reintentar. La
            // cancelación tampoco se reintenta.
            if case .rateLimited = error { throw error }
            response = try await client.search(query: query, cursor: cursor)
        } catch {
            if error.isCancellation { throw error }
            response = try await client.search(query: query, cursor: cursor)
        }
        let cards = response.items.compactMap { item -> VideoCard? in
            guard item.kind == "shorts" || item.item.type == "short" else { return nil }
            return item.item.asCard
        }
        return ShortPage(items: await markSaved(cards.map(Self.makeItem)), nextCursor: response.nextCursor)
    }

    // MARK: - Reproducción (TubeHaus HLS primero; escalera de sousvide de respaldo)

    /// Estado de la escalera de un ítem: lo que el documento de
    /// watch (y las re-resoluciones) fueron enseñando.
    private struct LadderState {
        var detail: ShortDetail?
        var airplayURL: URL?
        var manifestURL: URL?
        var progressiveURL: URL?
        var triedURLs: Set<String> = []
        var loaded = false
    }
    private var ladders: [String: LadderState] = [:]

    /// La reproducción (v0.1.6): el peldaño 0 es el HLS de
    /// TubeHaus — una URL por vídeo, con el Bearer del
    /// emparejamiento como cabecera del asset — y los peldaños
    /// siguientes son la escalera de sousvide DESPLAZADA (su
    /// intento 0 es aquí el 1): si TubeHaus falla para un vídeo
    /// concreto, el pool baja a sousvide antes de enseñar el
    /// error. Sin vínculo de TubeHaus (sin token), el peldaño 0
    /// es directamente el 0 de sousvide, como siempre.
    ///
    /// El detalle del espectador sigue saliendo del documento
    /// de watch de sousvide: en el peldaño 0 se pide en MEJOR
    /// ESFUERZO y sin bloquear — si falla, el short suena
    /// igual, solo sin conteos hasta que un peldaño de
    /// sousvide lo resuelva.
    func resolvePlayback(_ item: ShortItem, attempt: Int) async throws -> ResolvedPlayback {
        if attempt == 0, let hls = await tubehaus.hlsPlayback(videoID: item.id) {
            var state = ladders[item.id] ?? LadderState()
            if !state.loaded, let document = try? await client.watch(id: item.id) {
                absorb(document, into: &state, baseURL: await client.baseURL)
                state.loaded = true
                ladders[item.id] = state
            }
            return ResolvedPlayback(
                url: hls.url, detail: state.detail, headers: hls.headers,
                forceMaximumQuality: true
            )
        }
        return try await sousvidePlayback(item, attempt: max(0, attempt - 1))
    }

    /// La escalera de sousvide v0.2.1, guiada por el FALLO y
    /// ordenada por la preferencia de formato (ítem 15):
    ///
    /// 0. La primera fuente del documento: el HLS de AirPlay de la
    ///    instancia (en «compatible», si no hay AirPlay, el
    ///    progresivo H.264; el manifiesto directo queda relegado).
    /// 1. El manifiesto HLS directo, si es distinto (en
    ///    «compatible» NO: va al final).
    /// 2. Re-resolución `protocol=hls`: URL recién firmada
    ///    saltando la que falló (las de AirPlay caducan).
    /// 3. Re-resolución `protocol=sabr`: el servidor mezcla un
    ///    intento directo nuevo y puede traer el HLS que faltaba.
    /// 4. El MP4 progresivo; en «compatible», tras él, el
    ///    manifiesto relegado como último recurso.
    ///
    /// El pool llama con `attempt` creciente cada vez que una URL
    /// falla AL REPRODUCIR (no solo al resolver): en v0.1.0 se
    /// resolvía una sola URL por adelantado y un fallo transitorio
    /// (firma caducada, red) condenaba el ítem toda la sesión.
    private func sousvidePlayback(_ item: ShortItem, attempt: Int) async throws -> ResolvedPlayback {
        let preference = PlaybackPreferences.formatPreference
        var state = ladders[item.id] ?? LadderState()
        if !state.loaded {
            let document = try await client.watch(id: item.id)
            absorb(document, into: &state, baseURL: await client.baseURL)
            state.loaded = true
            ladders[item.id] = state
        }

        /// `isHLS` marca las rutas a las que el pool fuerza la
        /// calidad máxima (v0.1.8): el AirPlay y el manifiesto
        /// son HLS; el progresivo es un MP4 y queda como estaba.
        func pick(_ url: URL?, isHLS: Bool) -> ResolvedPlayback? {
            guard let url, !state.triedURLs.contains(url.absoluteString) else { return nil }
            state.triedURLs.insert(url.absoluteString)
            ladders[item.id] = state
            return ResolvedPlayback(url: url, detail: state.detail, forceMaximumQuality: isHLS)
        }

        switch attempt {
        case 0:
            if let resolved = pick(state.airplayURL, isHLS: true) { return resolved }
            if preference != "compatible", let resolved = pick(state.manifestURL, isHLS: true) { return resolved }
            if let resolved = pick(state.progressiveURL, isHLS: false) { return resolved }
            return try await reresolve(item, protocol: "hls", preference: preference)
        case 1:
            if preference != "compatible", let resolved = pick(state.manifestURL, isHLS: true) { return resolved }
            return try await reresolve(item, protocol: "hls", preference: preference)
        case 2:
            return try await reresolve(item, protocol: "sabr", preference: preference)
        case 3:
            if let resolved = pick(state.progressiveURL, isHLS: false) { return resolved }
            if preference == "compatible", let resolved = pick(state.manifestURL, isHLS: true) { return resolved }
            throw ShortSourceError.message("Este short no trajo ninguna fuente reproducible.")
        default:
            if preference == "compatible", let resolved = pick(state.manifestURL, isHLS: true) { return resolved }
            if let resolved = pick(state.progressiveURL, isHLS: false) { return resolved }
            throw ShortSourceError.message("Este short no trajo ninguna fuente reproducible.")
        }
    }

    /// Un peldaño de re-resolución: pide el documento parcial con
    /// el protocolo dado y prueba lo que traiga de nuevo — primero
    /// el AirPlay recién firmado, luego el manifiesto, luego el
    /// progresivo refrescado — saltando toda URL ya probada.
    private func reresolve(_ item: ShortItem, protocol proto: String, preference: String) async throws -> ResolvedPlayback {
        var state = ladders[item.id] ?? LadderState()
        guard let document = try? await client.watchPlayback(id: item.id, protocol: proto) else {
            // Sin re-resolución posible: el progresivo conocido o nada.
            if let url = state.progressiveURL, !state.triedURLs.contains(url.absoluteString) {
                state.triedURLs.insert(url.absoluteString)
                ladders[item.id] = state
                return ResolvedPlayback(url: url, detail: state.detail)
            }
            throw ShortSourceError.message("Este short no trajo ninguna fuente reproducible.")
        }
        absorb(document, into: &state, baseURL: await client.baseURL)
        state.loaded = true
        ladders[item.id] = state
        // Orden de siempre — AirPlay, manifiesto, progresivo —;
        // los dos primeros son HLS y fuerzan la calidad máxima
        // en el pool (v0.1.8); el progresivo, no.
        let candidates: [(url: URL?, isHLS: Bool)] = [
            (state.airplayURL, true),
            (state.manifestURL, true),
            (state.progressiveURL, false)
        ]
        for candidate in candidates {
            if let url = candidate.url, !state.triedURLs.contains(url.absoluteString) {
                state.triedURLs.insert(url.absoluteString)
                ladders[item.id] = state
                return ResolvedPlayback(
                    url: url, detail: state.detail,
                    forceMaximumQuality: candidate.isHLS
                )
            }
        }
        throw ShortSourceError.message("Este short no trajo ninguna fuente reproducible.")
    }

    /// Aprende de un documento de watch: el detalle del espectador
    /// y las tres URLs de la escalera (absolutas contra la base).
    private func absorb(_ document: WatchDocument, into state: inout LadderState, baseURL: URL) {
        func absolute(_ raw: String) -> URL? {
            URL(string: raw, relativeTo: baseURL)?.absoluteURL
        }
        if let counts = document.counts {
            state.detail = ShortDetail(
                likeCount: counts.likes,
                dislikeCount: counts.dislikes,
                commentCount: counts.comments,
                liked: document.viewer.map { $0.rating == 1 },
                following: document.viewer?.subscribed,
                channelAvatarURL: document.channel?.avatarUrl.flatMap(URL.init(string:)),
                channelHandle: document.channel?.handle
            )
        } else if let viewer = document.viewer {
            state.detail = ShortDetail(
                likeCount: nil, dislikeCount: nil, commentCount: nil,
                liked: viewer.rating == 1, following: viewer.subscribed,
                channelAvatarURL: document.channel?.avatarUrl.flatMap(URL.init(string:)),
                channelHandle: document.channel?.handle
            )
        }
        if let airplay = document.playback?.airplay?.url {
            state.airplayURL = absolute(airplay)
        }
        if let manifest = document.playback?.manifest,
           manifest.kind == "url", manifest.format == "hls",
           let raw = manifest.url {
            state.manifestURL = absolute(raw)
        }
        if let progressive = document.playback?.progressive?.url {
            state.progressiveURL = absolute(progressive)
        }
    }

    // MARK: - Guardados («Ver más tarde» de sousvide)

    /// El guardado de YouTube es REAL y vive en el servidor: la
    /// biblioteca de playlists de sousvide trae una lista del
    /// sistema con `kind == watch_later`. Guardar = añadir a esa
    /// lista; la pestaña Guardados la lee paginada.
    private var watchLaterID: String?
    /// Ids guardados conocidos en la sesión, para pintar el
    /// marcador en cualquier lista sin una llamada por ítem.
    private var savedIDs: Set<String>?
    private var savedIDsLoaded = false

    private func watchLaterPlaylistID() async throws -> String {
        if let watchLaterID { return watchLaterID }
        let rows = try await client.playlists()
        guard let row = rows.first(where: { $0.kind == "watch_later" }) else {
            throw ShortSourceError.message("Tu cuenta de sousvide no tiene lista «Ver más tarde».")
        }
        watchLaterID = row.id
        return row.id
    }

    private func ensureSavedIDs() async {
        guard !savedIDsLoaded else { return }
        savedIDsLoaded = true
        guard let playlistID = try? await watchLaterPlaylistID(),
              let document = try? await client.playlist(id: playlistID, cursor: nil)
        else {
            savedIDs = []
            return
        }
        savedIDs = Set(document.videos.map(\.videoId))
    }

    private func markSaved(_ items: [ShortItem]) async -> [ShortItem] {
        await ensureSavedIDs()
        guard let savedIDs, !savedIDs.isEmpty else { return items }
        return items.map { item in
            var item = item
            if savedIDs.contains(item.id) { item.isSaved = true }
            return item
        }
    }

    func setSaved(_ item: ShortItem, saved: Bool) async throws {
        let playlistID = try await watchLaterPlaylistID()
        if saved {
            _ = try await client.addToPlaylist(playlistId: playlistID, videoId: item.id)
            savedIDs?.insert(item.id)
        } else {
            await client.removeFromPlaylist(playlistId: playlistID, videoId: item.id)
            savedIDs?.remove(item.id)
        }
    }

    func savedPage(cursor: String?) async throws -> ShortPage {
        let playlistID = try await watchLaterPlaylistID()
        let document = try await client.playlist(id: playlistID, cursor: cursor)
        let items = document.videos.compactMap { entry -> ShortItem? in
            guard entry.unavailable != true else { return nil }
            return ShortItem(
                id: entry.videoId,
                title: entry.title ?? "",
                channelID: entry.channelId,
                channelName: entry.channelTitle ?? "",
                channelHandle: nil,
                channelAvatarURL: nil,
                thumbnailURL: entry.thumbnailUrl.flatMap(URL.init(string:)),
                likeCount: nil,
                commentCount: nil,
                isSaved: true,
                publishedAt: entry.publishedAt?.date,
                duration: entry.duration,
                directVideoURL: nil,
                shareURL: URL(string: "https://www.youtube.com/shorts/\(entry.videoId)")
            )
        }
        return ShortPage(items: items, nextCursor: document.nextCursor)
    }

    // MARK: - Descarga

    /// El mejor (y único) progresivo que sousvide expone por video:
    /// el `playback.progressive` del documento de watch (itag 18,
    /// 360p, en los shorts muestreados). Si el documento no lo
    /// trae, el short solo existe como HLS adaptable y NO se puede
    /// guardar como archivo: se devuelve nil y la interfaz lo dice.
    func progressiveDownloadURL(_ item: ShortItem) async throws -> URL? {
        if let state = ladders[item.id], let url = state.progressiveURL {
            return url
        }
        var state = ladders[item.id] ?? LadderState()
        let document = try await client.watch(id: item.id)
        absorb(document, into: &state, baseURL: await client.baseURL)
        state.loaded = true
        ladders[item.id] = state
        return state.progressiveURL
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
    /// siguiente tanda, como hace su reproductor web. La semilla
    /// PERSISTE: es la mitad del «al reabrir son los mismos».
    func reportViewing(_ item: ShortItem, watchedSeconds: Double) async {
        let length = item.duration ?? 0
        if item.liked || (length > 0 && watchedSeconds >= 0.8 * length) {
            seedID = item.id
            UserDefaults.standard.set(item.id, forKey: Self.seedKey)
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

    /// El conteo de comentarios para el riel (frente E): el feed
    /// de TubeHaus no lo trae y el documento de watch solo a
    /// veces, así que se pide la primera página del endpoint de
    /// comentarios — que SÍ devuelve `commentCount` — solo del
    /// ítem que se hace actual, y se cachea por ítem en la
    /// fuente. Nada de pedir conteos de toda la lista.
    private var commentCounts: [String: Int] = [:]

    func commentCount(for item: ShortItem) async -> Int? {
        if let cached = commentCounts[item.id] { return cached }
        guard let response = try? await client.comments(videoId: item.id, cursor: nil),
              let count = response.commentCount
        else { return nil }
        commentCounts[item.id] = count
        return count
    }

    func comments(_ item: ShortItem, cursor: String?) async throws -> ShortCommentsPage {
        let response = try await client.comments(videoId: item.id, cursor: cursor)
        if let count = response.commentCount {
            commentCounts[item.id] = count
        }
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
            publishedAt: card.publishedAt?.date,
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
            publishedAt: item.published.map { Date(timeIntervalSince1970: $0) },
            duration: item.len.map(Double.init),
            keywords: item.tags ?? [],
            directVideoURL: nil,
            shareURL: URL(string: "https://www.youtube.com/shorts/\(item.id)")
        )
    }
}
