import Foundation

enum SousVideError: Error {
    /// Error con el sobre de la API: código y mensaje del servidor.
    case api(code: String, message: String, status: Int)
    /// HTTP sin sobre de error decodificable.
    case http(status: Int)
    /// 429 o 503 RATE_LIMITED (YouTube limitando al servidor, casi siempre).
    case rateLimited(retryAfter: Int?)
    /// La sesión expiró o el token de refresco ya no sirve.
    case sessionExpired
    /// La URL no respondió como una instancia de sousvide.
    case notSousVide
    case transport(String)

    var userMessage: String {
        switch self {
        case .api(let code, let message, _):
            switch code {
            case "INVALID_CREDENTIALS":
                return "Usuario o contraseña incorrectos."
            case "RATE_LIMITED":
                return "YouTube está limitando al servidor en este momento. Espera un poco y vuelve a intentarlo."
            case "VIDEO_NOT_FOUND":
                return "Ese video ya no está disponible."
            case "UPSTREAM":
                return "YouTube no respondió. Inténtalo de nuevo en un momento."
            default:
                return message
            }
        case .http(let status):
            return "El servidor respondió con un error (\(status))."
        case .rateLimited:
            return "YouTube está limitando al servidor en este momento. Espera un poco y vuelve a intentarlo."
        case .sessionExpired:
            return "Tu sesión expiró. Inicia sesión de nuevo."
        case .notSousVide:
            return "Esa dirección no parece una instancia de sousvide."
        case .transport(let detail):
            return "No se pudo conectar con la instancia. \(detail)"
        }
    }
}

extension Error {
    /// ¿Es una cancelación? Una petición cancelada (la tarea de la
    /// vista se fue, un pull-to-refresh nuevo sustituyó al anterior,
    /// el sistema paró trabajo que ya no hacía falta) NO es un error
    /// para el usuario: es el funcionamiento normal de la concurrencia.
    /// Nunca debe llegar a un mensaje en pantalla — en 0.1.5 el aviso
    /// de refresco enseñó «No se pudo conectar con la instancia.
    /// cancelled» sobre un Inicio perfectamente cargado, porque el
    /// `URLError.cancelled` (-999) se envolvía como error de transporte.
    var isCancellation: Bool {
        if self is CancellationError { return true }
        if let urlError = self as? URLError, urlError.code == .cancelled { return true }
        return false
    }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    func encode(to encoder: Encoder) throws {
        try value.encode(to: encoder)
    }
}

private struct EmptyResponse: Decodable {}

private struct LoginBody: Encodable {
    let username: String
    let password: String
    let client: String
    let deviceName: String?
    let appVersion: String?
}

private struct RefreshBody: Encodable {
    let refreshToken: String
}

/// Cliente de la API nativa de sousvide.
/// Maneja el token de acceso (10 min, en memoria), el de refresco
/// (en el Keychain, con rotación en cada uso) y el reintento tras un 401.
actor APIClient {
    private(set) var baseURL: URL
    private var accessToken: String?
    /// Cuándo caduca el token de acceso en memoria, según el `expiresIn`
    /// de la última respuesta de autenticación (10 min en el servidor).
    private var accessTokenExpiresAt: Date?
    private var refreshTask: Task<AuthSessionResponse, Error>?
    private let urlSession: URLSession

    init(baseURL: URL) {
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        self.urlSession = URLSession(configuration: config)
    }

    func setBaseURL(_ url: URL) {
        baseURL = url
    }

    // MARK: - Autenticación

    func fetchInstance() async throws -> InstanceInfo {
        try await request(method: "GET", path: "/api/instance", authorize: false)
    }

    func login(username: String, password: String, deviceName: String?) async throws -> AuthSessionResponse {
        let body = LoginBody(
            username: username,
            password: password,
            client: "ios",
            deviceName: deviceName,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        )
        let response: AuthSessionResponse = try await request(
            method: "POST", path: "/api/auth/sessions", body: body, authorize: false
        )
        adopt(response)
        return response
    }

    /// Restablece la sesión con el token de refresco guardado.
    func restoreSession() async throws -> AuthSessionResponse {
        try await refreshSession()
    }

    func logout(sessionId: String?) async {
        if let sessionId, !sessionId.isEmpty, accessToken != nil {
            let _: EmptyResponse? = try? await request(
                method: "DELETE", path: "/api/auth/sessions/\(sessionId)", authorize: true
            )
        }
        accessToken = nil
        accessTokenExpiresAt = nil
        KeychainStore.deleteRefreshToken()
    }

    private func adopt(_ response: AuthSessionResponse) {
        accessToken = response.accessToken
        accessTokenExpiresAt = Date().addingTimeInterval(TimeInterval(response.expiresIn ?? 600))
        KeychainStore.saveRefreshToken(response.refreshToken)
    }

    /// Refresca el token de acceso, agrupando llamadas simultáneas en una sola.
    /// La rotación es estricta: el token nuevo reemplaza al guardado de inmediato;
    /// el servidor tolera una repetición dentro de 30 s si la respuesta se perdió.
    private func refreshSession() async throws -> AuthSessionResponse {
        if let refreshTask {
            return try await refreshTask.value
        }
        guard let stored = KeychainStore.loadRefreshToken() else {
            throw SousVideError.sessionExpired
        }
        let task = Task<AuthSessionResponse, Error> {
            try await self.rawRefresh(refreshToken: stored)
        }
        refreshTask = task
        do {
            let response = try await task.value
            refreshTask = nil
            adopt(response)
            return response
        } catch {
            refreshTask = nil
            if case SousVideError.api(let code, _, _) = error, code == "INVALID_REFRESH_TOKEN" {
                accessToken = nil
                KeychainStore.deleteRefreshToken()
                throw SousVideError.sessionExpired
            }
            throw error
        }
    }

    /// Renueva el token de acceso si está caducado o a punto de
    /// caducar, llamado desde FUERA de cualquier carga: al volver la
    /// app a primer plano y al aparecer Inicio. Es el mismo refresco
    /// anticipado que precede a cada petición autorizada, pero hecho
    /// en momentos muertos para que el pull-to-refresh casi nunca
    /// tenga que renovar primero: la renovación es un viaje de red
    /// completo dentro de la tarea del gesto, y si la cancelación de
    /// esa tarea caía en esa ventana, la petición del feed ni siquiera
    /// llegaba a salir (diagnosticado en 0.1.9 con la tabla de eventos
    /// del servidor: cero peticiones `/api/feed` en una noche de uso).
    func renewAccessTokenIfNeeded() async {
        await ensureFreshAccessToken()
    }

    /// Deja el token de acceso fresco ANTES de una petición autorizada,
    /// como hace el arranque en frío (que restablece la sesión primero y
    /// luego carga). Sin esto, la primera petición tras los 10 minutos
    /// del token dependía entera de la cadena reactiva «401 → refrescar
    /// → reintentar» a mitad de la carga, y cualquier tropiezo de esa
    /// cadena dejaba la pantalla con el contenido anterior. No lanza:
    /// si el refresco anticipado falla, la petición sale con el token
    /// que haya y la cadena del 401 decide y reporta como siempre.
    private func ensureFreshAccessToken() async {
        if accessToken == nil {
            if KeychainStore.loadRefreshToken() != nil {
                _ = try? await refreshSession()
            }
            return
        }
        guard let expiresAt = accessTokenExpiresAt,
              Date().addingTimeInterval(30) >= expiresAt else { return }
        _ = try? await refreshSession()
    }

    private func rawRefresh(refreshToken: String) async throws -> AuthSessionResponse {
        try await request(
            method: "POST",
            path: "/api/auth/refresh",
            body: RefreshBody(refreshToken: refreshToken),
            authorize: false
        )
    }

    // MARK: - Rutas de contenido

    /// El feed de inicio NUNCA sale de una caché local: el servidor lo
    /// remuestrea en cada petición (y responde `no-store`), así que
    /// «actualizar» en Inicio tiene que ir a la red siempre, igual que
    /// recargar la home en la web. Sin esta política, un `URLRequest`
    /// por defecto podría resolver desde la caché compartida y la
    /// pantalla enseñaría la muestra anterior tal cual.
    func feed() async throws -> FeedResponse {
        try await request(
            method: "GET", path: "/api/feed", cachePolicy: .reloadIgnoringLocalCacheData
        )
    }

    func subscriptionsFeed(cursor: String?) async throws -> SubscriptionsFeedResponse {
        var query: [URLQueryItem] = []
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(method: "GET", path: "/api/feed/subscriptions", query: query)
    }

    /// La página de directos: sin cursor trae la primera página, con
    /// el campo `live` (en directo ahora); con cursor, las siguientes
    /// páginas de directos terminados (`live` vuelve vacío).
    func liveFeed(cursor: String?) async throws -> LiveFeedResponse {
        var query: [URLQueryItem] = []
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(method: "GET", path: "/api/feed/live", query: query)
    }

    /// Cuántos canales suscritos están en directo ahora.
    func liveCount() async throws -> Int {
        let response: LiveCountResponse = try await request(method: "GET", path: "/api/feed/live-count")
        return response.count
    }

    func feedClick(videoId: String) async {
        struct ClickBody: Encodable { let videoId: String }
        let _: EmptyResponse? = try? await request(
            method: "POST", path: "/api/feed/click", body: ClickBody(videoId: videoId)
        )
    }

    /// Búsqueda de la instancia. `features` viaja como el filtro de
    /// Invidious/YouTube (`features=live` es el campo 8 del `sp` que
    /// el servidor construye): con él, la misma búsqueda devuelve
    /// los directos. La web lo usa para su chip «live»
    /// (`{ type: 'video', features: ['live'] }` en su página de
    /// búsqueda); sin este filtro, un directo solo aparece si
    /// YouTube lo mezcla en los resultados generales.
    func search(query: String, cursor: String?, features: String? = nil, type: String? = nil) async throws -> SearchResponse {
        var items = [URLQueryItem(name: "q", value: query)]
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let features { items.append(URLQueryItem(name: "features", value: features)) }
        if let type { items.append(URLQueryItem(name: "type", value: type)) }
        return try await request(method: "GET", path: "/api/search", query: items)
    }

    func searchSuggestions(query: String) async throws -> [String] {
        let response: SuggestionsResponse = try await request(
            method: "GET",
            path: "/api/search/suggestions",
            query: [URLQueryItem(name: "q", value: query)]
        )
        return response.suggestions
    }

    func playlists() async throws -> [PlaylistRow] {
        let response: PlaylistsResponse = try await request(method: "GET", path: "/api/playlists")
        return response.playlists
    }

    func playlist(id: String, cursor: String?) async throws -> PlaylistDocument {
        var query: [URLQueryItem] = []
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(method: "GET", path: "/api/playlists/\(id)", query: query)
    }

    func watch(id: String) async throws -> WatchDocument {
        try await request(method: "GET", path: "/api/watch/\(id)")
    }

    /// Solo la parte de reproducción del documento, resuelta sobre
    /// el protocolo pedido: la pide la escalera de reserva del
    /// reproductor cuando una fuente falla. Con `hls` trae la URL de
    /// AirPlay recién firmada (va firmada y caduca) o el manifiesto
    /// HLS directo — hay videos cuyo documento inicial llega sin HLS
    /// (resolución SABR) pero lo tienen por esta vía. Con `sabr` el
    /// servidor corre en paralelo un intento directo nuevo y MEZCLA
    /// su `airplay` y sus `sources` en el documento SABR: es la otra
    /// puerta a un AirPlay que la primera resolución no trajo.
    func watchPlayback(id: String, protocol proto: String = "hls") async throws -> WatchDocument {
        try await request(
            method: "GET",
            path: "/api/watch/\(id)",
            query: [
                URLQueryItem(name: "parts", value: "playback"),
                URLQueryItem(name: "protocol", value: proto),
            ]
        )
    }

    func patchWatch(id: String, body: WatchPatchBody) async throws -> WatchPatchResult {
        try await request(method: "PATCH", path: "/api/watch/\(id)", body: body)
    }

    /// Una página de comentarios del video (20 por página). Para las
    /// respuestas de un comentario se pasa su `repliesCursor` como
    /// `cursor` y la página devuelta trae las respuestas en `comments`.
    func comments(videoId: String, sort: String = "top", cursor: String?) async throws -> CommentsResponse {
        var query = [URLQueryItem(name: "sort", value: sort)]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(method: "GET", path: "/api/watch/\(videoId)/comments", query: query)
    }

    // MARK: - Canales y suscripciones

    func subscriptions() async throws -> [SubscriptionChannel] {
        let response: SubscriptionsResponse = try await request(method: "GET", path: "/api/subscriptions")
        return response.channels
    }

    /// Alta de suscripción: idempotente, devuelve el canal suscrito.
    func subscribe(channelId: String) async throws -> SubscriptionChannel {
        try await request(method: "PUT", path: "/api/subscriptions/\(channelId)")
    }

    /// Baja de suscripción: 204, también si no estaba suscrito.
    func unsubscribe(channelId: String) async {
        let _: EmptyResponse? = try? await request(method: "DELETE", path: "/api/subscriptions/\(channelId)")
    }

    func channel(id: String) async throws -> ChannelDocument {
        try await request(method: "GET", path: "/api/channels/\(id)")
    }

    /// Una página de una pestaña del canal. Todas menos `posts`
    /// devuelven la unión de ítems de búsqueda; `posts` usa
    /// `channelPosts`.
    func channelTab(id: String, tab: String, cursor: String?) async throws -> SearchResponse {
        var query: [URLQueryItem] = []
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(method: "GET", path: "/api/channels/\(id)/\(tab)", query: query)
    }

    func channelPosts(id: String, cursor: String?) async throws -> ChannelPostsResponse {
        var query: [URLQueryItem] = []
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(method: "GET", path: "/api/channels/\(id)/posts", query: query)
    }

    // MARK: - Escritura en playlists

    /// Crea una playlist del usuario y devuelve su cabecera.
    func createPlaylist(title: String) async throws -> PlaylistRow {
        struct CreateBody: Encodable { let title: String }
        return try await request(method: "POST", path: "/api/playlists", body: CreateBody(title: title))
    }

    /// Añade el video arriba de la playlist (201, o 200 si ya estaba).
    /// En `LL` equivale a un «me gusta» y en `HL` a registrar el
    /// visionado (409 si el historial está apagado).
    func addToPlaylist(playlistId: String, videoId: String) async throws -> PlaylistEntry {
        try await request(method: "PUT", path: "/api/playlists/\(playlistId)/videos/\(videoId)")
    }

    /// Quita el video de la playlist: 204, también si no estaba.
    func removeFromPlaylist(playlistId: String, videoId: String) async {
        let _: EmptyResponse? = try? await request(
            method: "DELETE", path: "/api/playlists/\(playlistId)/videos/\(videoId)"
        )
    }

    // MARK: - Cuenta y preferencias

    func account() async throws -> AccountResponse {
        try await request(method: "GET", path: "/api/account")
    }

    /// Mezcla las claves dadas en las preferencias guardadas y devuelve
    /// el objeto completo ya actualizado.
    func updatePreferences(_ patch: PreferencesPatch) async throws -> AccountPreferences {
        try await request(method: "PATCH", path: "/api/account/preferences", body: patch)
    }

    /// Igual, con claves arbitrarias (las de SponsorBlock por
    /// categoría, que son planas y una por categoría).
    func updatePreferences(fields: [String: PreferenceFieldValue]) async throws -> AccountPreferences {
        try await request(
            method: "PATCH", path: "/api/account/preferences", body: DynamicPreferencesPatch(fields: fields)
        )
    }

    // MARK: - Núcleo HTTP

    private func request<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        authorize: Bool = true,
        allowRetry: Bool = true,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> T {
        // Solo en la llamada externa (el reintento tras un 401 y el
        // propio refresco quedan fuera: uno ya trae token nuevo y el
        // otro no va autorizado).
        if authorize, allowRetry {
            await ensureFreshAccessToken()
        }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw SousVideError.transport("URL de instancia inválida.")
        }
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else {
            throw SousVideError.transport("URL de instancia inválida.")
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.cachePolicy = cachePolicy
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if authorize, let accessToken {
            urlRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try JSONEncoder().encode(AnyEncodable(value: body))
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: urlRequest)
        } catch {
            // La cancelación se propaga COMO cancelación, no envuelta
            // en un error de transporte: quien espera decide si le
            // importa (a las pantallas, no: ver `isCancellation`).
            if error.isCancellation { throw CancellationError() }
            // P1 (v0.1.4): jamás el localizedDescription crudo
            // (inglés del sistema) en un mensaje enseñable.
            if let urlError = error as? URLError {
                switch urlError.code {
                case .timedOut:
                    throw SousVideError.transport("El servidor está tardando mucho en responder. Inténtalo de nuevo en un momento.")
                case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                     .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                    throw SousVideError.transport("No se pudo conectar con el servidor. Revisa tu conexión e inténtalo de nuevo.")
                default:
                    throw SousVideError.transport("No se pudo conectar con el servidor.")
                }
            }
            throw SousVideError.transport("No se pudo conectar con el servidor.")
        }
        guard let http = response as? HTTPURLResponse else {
            throw SousVideError.transport("Respuesta no válida.")
        }

        if http.statusCode == 401, authorize, allowRetry {
            // El token de acceso caducó (10 min): refrescar y reintentar una vez.
            _ = try await refreshSession()
            return try await request(
                method: method, path: path, query: query,
                body: body, authorize: authorize, allowRetry: false,
                cachePolicy: cachePolicy
            )
        }

        if (200..<300).contains(http.statusCode) {
            if http.statusCode == 204 || data.isEmpty {
                if let empty = EmptyResponse() as? T { return empty }
                throw SousVideError.http(status: http.statusCode)
            }
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                if path == "/api/instance" { throw SousVideError.notSousVide }
                throw SousVideError.transport("La respuesta del servidor no se pudo leer.")
            }
        }

        let retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Int.init)
        if let errorBody = try? JSONDecoder().decode(APIErrorBody.self, from: data) {
            let detail = errorBody.error
            if detail.code == "RATE_LIMITED" {
                throw SousVideError.rateLimited(retryAfter: retryAfter)
            }
            throw SousVideError.api(code: detail.code, message: detail.message, status: http.statusCode)
        }
        if http.statusCode == 429 || http.statusCode == 503 {
            throw SousVideError.rateLimited(retryAfter: retryAfter)
        }
        throw SousVideError.http(status: http.statusCode)
    }
}
