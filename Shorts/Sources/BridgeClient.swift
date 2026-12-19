import Foundation
import Security

/// Ajustes del puente de Instagram: la URL (por defecto la IP fija
/// del CT 225 en la LAN) en UserDefaults y el token en el Keychain
/// (servicio propio, separado del de la sesión de sousvide).
enum BridgeSettings {
    private static let urlKey = "bridgeURL"
    static let defaultURL = "http://10.5.6.239:8931"

    static var baseURLString: String {
        get { UserDefaults.standard.string(forKey: urlKey) ?? defaultURL }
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
        case .transport(let detail): return "No se pudo conectar con el puente. \(detail)"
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
        // página en segundos (modo rápido + caché SWR) y sus
        // muros interiores cortan a los 50 s como muy tarde; un
        // timeout de cliente de 120 s solo servía para colgar la
        // interfaz y acabar en alerta modal. 30 s acompasan: lo
        // que no volvió en 30 s se enseña en línea («Instagram
        // está tardando…»), nunca como modal.
        config.timeoutIntervalForRequest = 30
        self.urlSession = URLSession(configuration: config)
    }

    func status() async throws -> BridgeStatus {
        try await request(method: "GET", path: "/status")
    }

    func feed(scope: String, cursor: String?) async throws -> BridgeFeedResponse {
        var query = [URLQueryItem(name: "scope", value: scope)]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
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
        } catch {
            if error.isCancellation { throw CancellationError() }
            throw BridgeError.transport(error.localizedDescription)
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
