import Foundation
import Security

/// Ajustes del puente de Instagram: la URL en UserDefaults y el
/// token en el Keychain (servicio propio, separado del de la
/// sesión de sousvide).
///
/// v0.1.4 (fuera de casa): la URL por defecto ya no es la IP de
/// la LAN — el puente se publica como el resto de servicios de
/// la casa, `https://igbridge.myhosts.work` (Caddy del CT 208 +
/// registro A en Cloudflare, verificado desde fuera: 200 con
/// token, 401 sin él). La app funciona igual en casa y fuera.
/// Migración amable: si la URL guardada es EXACTAMENTE la vieja
/// de la LAN, se reemplaza sola por la nueva al leerla — Enrique
/// no tiene que teclear nada al actualizar.
enum BridgeSettings {
    private static let urlKey = "bridgeURL"
    static let defaultURL = "https://igbridge.myhosts.work"
    /// La dirección de la LAN que fue el defecto hasta v0.1.3:
    /// solo se migra si coincide al carácter (una URL editada a
    /// mano por Enrique manda y no se toca).
    private static let legacyLANURL = "http://10.5.6.239:8931"

    static var baseURLString: String {
        get {
            let stored = UserDefaults.standard.string(forKey: urlKey)
            if stored == legacyLANURL {
                UserDefaults.standard.set(defaultURL, forKey: urlKey)
                return defaultURL
            }
            return stored ?? defaultURL
        }
        set { UserDefaults.standard.set(newValue, forKey: urlKey) }
    }

    static var baseURL: URL {
        URL(string: baseURLString) ?? URL(string: defaultURL)!
    }

    private static let tokenService = "work.myhosts.shorts.bridge"
    private static let tokenAccount = "token"

    static var token: String {
        get {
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
            else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
        set {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: tokenService,
                kSecAttrAccount as String: tokenAccount
            ]
            SecItemDelete(query as CFDictionary)
            guard let data = newValue.data(using: .utf8), !newValue.isEmpty else { return }
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(attributes as CFDictionary, nil)
        }
    }
}

enum BridgeError: Error {
    case server(kind: String, message: String)
    case http(Int)
    case transport(String)

    var userMessage: String {
        switch self {
        case .server(_, let message): return message
        case .http(let status): return "El puente respondió con un error (\(status))."
        case .transport(let detail): return detail
        }
    }

    /// El mensaje de la casa para un fallo de transporte, SIN el
    /// texto crudo del NSError (v0.1.4, P1: la banda enseñaba
    /// «No se pudo conectar con el puente. The request timed
    /// out.» — el `localizedDescription` en inglés de URLSession).
    /// Cada código conocido tiene su frase en español; el resto
    /// cae a una genérica, nunca al texto del sistema.
    static func transportMessage(for error: URLError) -> String {
        switch error.code {
        case .timedOut:
            return "Instagram está tardando mucho en responder. Inténtalo de nuevo en un momento."
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
             .notConnectedToInternet, .networkConnectionLost,
             .dataNotAllowed, .internationalRoamingOff:
            return "No se pudo conectar con el puente. Revisa tu conexión e inténtalo de nuevo."
        default:
            return "No se pudo conectar con el puente."
        }
    }
}

// MARK: - Formas del puente (CT 225)

struct BridgeStatus: Decodable {
    struct Capabilities: Decodable {
        let feed: Bool
        let like: Bool
        let commentsRead: Bool
        let commentsPost: Bool
        let follow: Bool
        let seen: Bool
        let save: Bool?
    }
    let state: String
    let detail: String?
    let username: String?
    let capabilities: Capabilities
}

struct BridgeUser: Decodable {
    let id: String
    let username: String
    let fullName: String?
    let avatarUrl: String?
    let isVerified: Bool?
}

struct BridgeMedia: Decodable {
    let id: String
    let pk: String?
    let code: String?
    let videoUrl: String?
    let thumbnailUrl: String?
    let width: Int?
    let height: Int?
    let duration: Double?
    let caption: String?
    let likeCount: Int?
    let commentCount: Int?
    let playCount: Int?
    let hasLiked: Bool?
    let takenAt: String?
    let user: BridgeUser
}

struct BridgeFeedResponse: Decodable {
    let items: [BridgeMedia]
    let nextCursor: String?
    /// El puente cortó la recolección porque Meta está frenando
    /// (presupuesto de punta a punta): la página puede venir
    /// vacía o parcial SIN que el feed esté agotado.
    let throttled: Bool?
}

struct BridgeComment: Decodable {
    let id: String
    let text: String
    let createdAt: String?
    let likeCount: Int?
    let user: BridgeUser
}

struct BridgeCommentsResponse: Decodable {
    let comments: [BridgeComment]
    let nextCursor: String?
}

struct BridgeCommentResponse: Decodable {
    let comment: BridgeComment
}

struct BridgeLikeResponse: Decodable {
    let liked: Bool
}

struct BridgeFollowResponse: Decodable {
    let following: Bool
}

struct BridgeSaveResponse: Decodable {
    let saved: Bool
}

private struct BridgeErrorBody: Decodable {
    let error: String
    let message: String?
}

/// Cliente HTTP del puente: token Bearer en cada llamada, errores
/// con la forma {error, message} del servicio.
actor BridgeClient {
    private let urlSession: URLSession

    init() {
        let config = URLSessionConfiguration.default
        // v0.1.3 (frente C): el puente nuevo responde la primera
        // página en segundos (modo rápido + caché SWR); un
        // timeout de cliente de 120 s solo servía para colgar la
        // interfaz y acabar en alerta modal. v0.1.4 (P0-3): los
        // muros del puente bajaron a 22/25 s (presupuesto/muro
        // exterior) y el cliente queda en 30 s, POR ENCIMA de
        // ellos: lo que el puente corta llega como página
        // parcial o `throttled`, no como timeout del cliente.
        config.timeoutIntervalForRequest = 30
        self.urlSession = URLSession(configuration: config)
    }

    func status() async throws -> BridgeStatus {
        try await request(method: "GET", path: "/status")
    }

    func feed(scope: String, cursor: String?, fresh: Bool = false) async throws -> BridgeFeedResponse {
        var query = [URLQueryItem(name: "scope", value: scope)]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        // Recarga manual (v0.1.4, P0-5): `fresh=1` le dice al
        // puente que no sirva su caché SWR — recolecta y
        // devuelve lo fresco. Solo tiene sentido sin cursor.
        if fresh, cursor == nil { query.append(URLQueryItem(name: "fresh", value: "1")) }
        return try await request(method: "GET", path: "/feed", query: query)
    }

    func media(id: String) async throws -> BridgeMedia {
        try await request(method: "GET", path: "/media", query: [URLQueryItem(name: "id", value: id)])
    }

    func comments(id: String, cursor: String?) async throws -> BridgeCommentsResponse {
        var query = [URLQueryItem(name: "id", value: id)]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(method: "GET", path: "/comments", query: query)
    }

    @discardableResult
    func setLiked(id: String, liked: Bool) async throws -> Bool {
        struct Body: Encodable { let id: String; let liked: Bool }
        let response: BridgeLikeResponse = try await request(
            method: "POST", path: "/like", body: Body(id: id, liked: liked)
        )
        return response.liked
    }

    func postComment(id: String, text: String) async throws -> BridgeComment {
        struct Body: Encodable { let id: String; let text: String }
        let response: BridgeCommentResponse = try await request(
            method: "POST", path: "/comments", body: Body(id: id, text: text)
        )
        return response.comment
    }

    @discardableResult
    func setFollowing(userId: String, follow: Bool) async throws -> Bool {
        struct Body: Encodable { let userId: String; let follow: Bool }
        let response: BridgeFollowResponse = try await request(
            method: "POST", path: "/follow", body: Body(userId: userId, follow: follow)
        )
        return response.following
    }

    @discardableResult
    func setSaved(id: String, saved: Bool) async throws -> Bool {
        struct Body: Encodable { let id: String; let saved: Bool }
        let response: BridgeSaveResponse = try await request(
            method: "POST", path: "/save", body: Body(id: id, saved: saved)
        )
        return response.saved
    }

    func saved(cursor: String?) async throws -> BridgeFeedResponse {
        var query: [URLQueryItem] = []
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(method: "GET", path: "/saved", query: query)
    }

    func markSeen(ids: [String]) async {
        struct Body: Encodable { let ids: [String] }
        struct OK: Decodable { let ok: Bool }
        let _: OK? = try? await request(method: "POST", path: "/seen", body: Body(ids: ids))
    }

    // MARK: - Núcleo

    private func request<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil
    ) async throws -> T {
        guard var components = URLComponents(url: BridgeSettings.baseURL, resolvingAgainstBaseURL: false) else {
            throw BridgeError.transport("URL del puente inválida.")
        }
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else {
            throw BridgeError.transport("URL del puente inválida.")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = BridgeSettings.token
        if !token.isEmpty {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try JSONEncoder().encode(AnyEncodableBox(value: body))
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: urlRequest)
        } catch let urlError as URLError {
            if urlError.code == .cancelled { throw CancellationError() }
            // P1 (v0.1.4): jamás el localizedDescription crudo.
            throw BridgeError.transport(BridgeError.transportMessage(for: urlError))
        } catch {
            if error.isCancellation { throw CancellationError() }
            throw BridgeError.transport("No se pudo conectar con el puente.")
        }
        guard let http = response as? HTTPURLResponse else {
            throw BridgeError.transport("Respuesta no válida.")
        }
        if (200..<300).contains(http.statusCode) {
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw BridgeError.transport("La respuesta del puente no se pudo leer.")
            }
        }
        if let errorBody = try? JSONDecoder().decode(BridgeErrorBody.self, from: data) {
            throw BridgeError.server(kind: errorBody.error, message: errorBody.message ?? "Error del puente.")
        }
        throw BridgeError.http(http.statusCode)
    }
}

private struct AnyEncodableBox: Encodable {
    let value: any Encodable
    func encode(to encoder: Encoder) throws {
        try value.encode(to: encoder)
    }
}
