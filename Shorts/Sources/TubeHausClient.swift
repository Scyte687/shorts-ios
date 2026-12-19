import Foundation
import Security

/// Cliente de TubeHaus (CT 219) para la fuente de YouTube: SOLO el
/// feed de Shorts y su señal de gustos. Es la mitad «descubrir» de
/// la fuente; la mitad «ver/comentar» es sousvide.
///
/// Superficie verificada el 2026-12-18 en el código del propio
/// servidor (repo de estudio de la casa, la misma familia que el
/// CT 219 v2.10.0):
///
/// - `GET /api/p/yt/shorts/next?n=&region=US&seq=1&seed=&skip=`:
///   el motor de Shorts de TubeHaus — pools de candidatos
///   (shorts de suscripciones por RSS, la secuencia
///   `reel_watch_sequence` de YouTube tras los que terminó/le
///   gustaron, canales y palabras que le gustan, populares),
///   puntuados por un perfil que aprende EN el servidor; un short
///   visto no vuelve en 30 días. Los ítems son metadatos
///   {id, title, author, authorId, views, published, len, src}.
/// - `POST /api/p/yt/shorts/sig`: la señal de un visionado
///   {id, authorId, author, title, keywords, genre, watched, len,
///   liked, disliked} — alimenta ese perfil. NO es un «me gusta»
///   de YouTube (TubeHaus no tiene cuenta de Google): es su sistema
///   de recomendación local, y la app lo usa como tal, sin
///   disfrazarlo de otra cosa.
/// - Autenticación: el emparejamiento de apps de TubeHaus
///   (`POST /api/p/auth/app/start` → Enrique aprueba en su
///   navegador → `GET /api/p/auth/app/poll` devuelve un Bearer de
///   30 días), el mismo flujo que la app TubeHaus Music ya usa.
///   El token vive en el Keychain (servicio propio).
actor TubeHausClient {
    static let baseURL = URL(string: "https://tubehaus.myhosts.work")!

    private let urlSession: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        self.urlSession = URLSession(configuration: config)
    }

    // MARK: - Token (Keychain)

    private static let tokenService = "work.myhosts.shorts.tubehaus"
    private static let tokenAccount = "token"
    private static let userKey = "tubehausUser"

    static var storedUser: String? {
        UserDefaults.standard.string(forKey: userKey)
    }

    var hasToken: Bool { Self.loadToken() != nil }

    static func loadToken() -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tokenService,
            kSecAttrAccount as String: tokenAccount
        ]
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func saveToken(_ token: String, user: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tokenService,
            kSecAttrAccount as String: tokenAccount
        ]
        SecItemDelete(query as CFDictionary)
        if let data = token.data(using: .utf8) {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(attributes as CFDictionary, nil)
        }
        UserDefaults.standard.set(user, forKey: userKey)
    }

    static func clearToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tokenService,
            kSecAttrAccount as String: tokenAccount
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: userKey)
    }

    // MARK: - Emparejamiento

    struct PairStart: Decodable {
        let code: String
        let path: String
    }

    enum PairPoll {
        case waiting
        case paired(token: String, user: String)
        case expired
    }

    private struct PairPollBody: Decodable {
        let waiting: Bool?
        let token: String?
        let user: String?
    }

    func pairStart(name: String) async throws -> PairStart {
        struct Body: Encodable { let name: String }
        return try await request(
            method: "POST", path: "/api/p/auth/app/start",
            body: Body(name: name), authorize: false
        )
    }

    /// 404 = código expirado (respuesta válida del flujo).
    func pairPoll(code: String) async throws -> PairPoll {
        let (data, status) = try await raw(
            method: "GET", path: "/api/p/auth/app/poll",
            query: [URLQueryItem(name: "c", value: code)], authorize: false
        )
        if status == 404 { return .expired }
        guard status == 200 else { throw ShortSourceError.message("TubeHaus respondió \(status) al sondear el emparejamiento.") }
        let body = try JSONDecoder().decode(PairPollBody.self, from: data)
        if let token = body.token, let user = body.user {
            return .paired(token: token, user: user)
        }
        return .waiting
    }

    // MARK: - Shorts

    struct ShortsNextResponse: Decodable {
        struct Item: Decodable {
            let id: String
            let title: String?
            let author: String?
            let authorId: String?
            let views: Int?
            let published: Double?
            let len: Int?
            let src: String?
            let tags: [String]?
        }
        let items: [Item]
    }

    /// Una tanda del feed de Shorts. `seq=1` es el modo del
    /// reproductor de Shorts de su web: con `seed` (el short desde
    /// el que se abrió) y `skip` (los ya enseñados en la sesión).
    func shortsNext(amount: Int, seed: String?, skip: [String]) async throws -> [ShortsNextResponse.Item] {
        var query = [
            URLQueryItem(name: "n", value: String(amount)),
            URLQueryItem(name: "region", value: "US"),
            URLQueryItem(name: "seq", value: "1"),
        ]
        if let seed, !seed.isEmpty {
            query.append(URLQueryItem(name: "seed", value: seed))
        }
        if !skip.isEmpty {
            query.append(URLQueryItem(name: "skip", value: skip.suffix(200).joined(separator: ",")))
        }
        let response: ShortsNextResponse = try await request(
            method: "GET", path: "/api/p/yt/shorts/next", query: query, authorize: true
        )
        return response.items
    }

    /// La URL de reproducción HLS de un video y la cabecera que
    /// el asset debe mandar: `GET /api/p/hls/<id>.m3u8`, lista
    /// maestra nativa para AVPlayer (H.264/AAC, 360p–1080p,
    /// audio original y doblajes como grupos del manifiesto);
    /// los segmentos SABR los resuelve el propio servidor, así
    /// que para la app es un HLS cualquiera con Bearer. nil si
    /// TubeHaus no está vinculado (sin token no hay URL que
    /// pedir: el llamante cae a su respaldo).
    func hlsPlayback(videoID: String) -> (url: URL, headers: [String: String])? {
        guard let token = Self.loadToken(),
              let url = URL(string: "\(Self.baseURL.absoluteString)/api/p/hls/\(videoID).m3u8")
        else { return nil }
        return (url, ["Authorization": "Bearer \(token)"])
    }

    struct SignalBody: Encodable {
        let id: String
        let authorId: String?
        let author: String?
        let title: String?
        let keywords: [String]
        let watched: Double
        let len: Int
        let liked: Bool
        let disliked: Bool
    }

    struct SignalResponse: Decodable {
        let ok: Bool?
    }

    /// La señal de un visionado; silenciosa si falla (es un sistema
    /// de recomendación, no una acción del usuario que haya que
    /// confirmar).
    func sendSignal(_ body: SignalBody) async {
        let _: SignalResponse? = try? await request(
            method: "POST", path: "/api/p/yt/shorts/sig", body: body, authorize: true
        )
    }

    // MARK: - Núcleo HTTP

    private func raw(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        authorize: Bool
    ) async throws -> (Data, Int) {
        guard var components = URLComponents(url: Self.baseURL, resolvingAgainstBaseURL: false) else {
            throw ShortSourceError.message("URL de TubeHaus inválida.")
        }
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else {
            throw ShortSourceError.message("URL de TubeHaus inválida.")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if authorize, let token = Self.loadToken() {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try JSONEncoder().encode(TubeHausEncodableBox(value: body))
        }
        do {
            let (data, response) = try await urlSession.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw ShortSourceError.message("Respuesta no válida de TubeHaus.")
            }
            return (data, http.statusCode)
        } catch let error as ShortSourceError {
            throw error
        } catch {
            if error.isCancellation { throw CancellationError() }
            // P1 (v0.1.4): sin el localizedDescription crudo.
            throw ShortSourceError.message("No se pudo conectar con TubeHaus.")
        }
    }

    private func request<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        authorize: Bool
    ) async throws -> T {
        let (data, status) = try await raw(
            method: method, path: path, query: query, body: body, authorize: authorize
        )
        guard (200..<300).contains(status) else {
            throw ShortSourceError.message("TubeHaus respondió \(status) en \(path).")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ShortSourceError.message("La respuesta de TubeHaus no se pudo leer.")
        }
    }
}

private struct TubeHausEncodableBox: Encodable {
    let value: any Encodable
    func encode(to encoder: Encoder) throws {
        try value.encode(to: encoder)
    }
}
