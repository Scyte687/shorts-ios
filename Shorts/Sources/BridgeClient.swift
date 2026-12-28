import Foundation
import Security

/// Ajustes del puente de Instagram (PuenteReels, CT 232 `igpuente`):
/// la URL en UserDefaults y el token Bearer en el Keychain (servicio
/// propio, separado del de la sesión de sousvide y del de TubeHaus).
///
/// El valor por defecto vuelve a ser el nombre público de siempre
/// (`https://igbridge.myhosts.work`), ahora publicado por el Caddy
/// del CT 208 hacia el PuenteReels del CT 232. La app funciona igual
/// en casa y fuera. Migración amable: si la URL guardada es
/// EXACTAMENTE la vieja de la LAN del puente anterior, se reemplaza
/// sola por la nueva al leerla — Enrique no tiene que teclear nada al
/// actualizar.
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
    case server(code: String, message: String)
    case http(Int)
    case transport(String)

    var userMessage: String {
        switch self {
        case .server(let code, let message):
            switch code {
            case "cache_vacia":
                return "El puente de Instagram todavía no tiene reels en caché. Se llenará en la próxima carga automática."
            case "kill_switch":
                return "El puente de Instagram está detenido (kill-switch)."
            case "no_autorizado":
                return "El token del puente de Instagram no es válido. Revísalo en Ajustes."
            default:
                return message.isEmpty ? "El puente de Instagram respondió con un error (\(code))." : message
            }
        case .http(let status):
            if status == 401 {
                return "El token del puente de Instagram no es válido. Revísalo en Ajustes."
            }
            return "El puente de Instagram respondió con un error (\(status))."
        case .transport(let detail):
            return detail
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

// MARK: - Formas del puente (PuenteReels, CT 232)

/// `GET /status` de PuenteReels. El JSON usa snake_case y el cliente
/// lo decodifica con `.convertFromSnakeCase`.
struct BridgeStatus: Decodable {
    struct Cache: Decodable {
        let exists: Bool?
        let stale: Bool?
        let itemCount: Int?
        let generatedAt: String?
        let expiresAt: String?
    }

    struct LastError: Decodable {
        let code: String?
        let detail: String?
        let at: String?
    }

    let schemaVersion: Int?
    let state: String
    let killSwitch: Bool?
    let cache: Cache?
    let lastError: LastError?
    let lastSuccessAt: String?
    let nextWindowAt: String?
}

/// `GET /feed` de PuenteReels: la caché local de Reels de la cuenta
/// secundaria. Solo lectura; no hay endpoints de like, guardar,
/// comentarios ni seguir.
struct BridgeFeedResponse: Decodable {
    let schemaVersion: Int?
    let generatedAt: String?
    let expiresAt: String?
    let stale: Bool?
    let items: [BridgeFeedItem]
}

struct BridgeAuthor: Decodable {
    let username: String
    let displayName: String?
}

struct BridgeFeedItem: Decodable {
    let id: String
    let videoUrl: String?
    let coverUrl: String?
    let author: BridgeAuthor
    let caption: String?
    let permalink: String?
    let durationSeconds: Double?
    let publishedAt: String?
}

private struct BridgeErrorBody: Decodable {
    let error: String
    let message: String?
}

/// Cliente HTTP del puente: token Bearer en cada llamada, solo GET
/// (`/status` y `/feed`). El servicio hace el resto (proxy, cadencia,
/// caché y hard-stop de sesión); la app nunca dispara llamadas a
/// Instagram.
actor BridgeClient {
    private let urlSession: URLSession
    private let decoder: JSONDecoder

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        self.urlSession = URLSession(configuration: config)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = decoder
    }

    func status() async throws -> BridgeStatus {
        try await request(path: "/status")
    }

    func feed() async throws -> BridgeFeedResponse {
        try await request(path: "/feed")
    }

    // MARK: - Núcleo

    private func request<T: Decodable>(path: String) async throws -> T {
        guard var components = URLComponents(url: BridgeSettings.baseURL, resolvingAgainstBaseURL: false) else {
            throw BridgeError.transport("URL del puente inválida.")
        }
        components.path = path
        guard let url = components.url else {
            throw BridgeError.transport("URL del puente inválida.")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = BridgeSettings.token
        if !token.isEmpty {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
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
                return try decoder.decode(T.self, from: data)
            } catch {
                throw BridgeError.transport("La respuesta del puente no se pudo leer.")
            }
        }
        if let errorBody = try? JSONDecoder().decode(BridgeErrorBody.self, from: data) {
            throw BridgeError.server(
                code: errorBody.error,
                message: errorBody.message ?? ""
            )
        }
        throw BridgeError.http(http.statusCode)
    }
}
