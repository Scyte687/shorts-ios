import Foundation
import UIKit

/// Estado de la sesión contra la instancia de sousvide: la misma
/// mecánica que la app hermana (token de acceso en memoria, el de
/// refresco en el Keychain con su propio servicio
/// `work.myhosts.shorts`). Sin preferencias de cuenta: esta app no
/// las lee ni las escribe.
@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var user: User?
    @Published private(set) var isRestoring = true

    let client: APIClient

    private let defaults = UserDefaults.standard
    private enum Keys {
        static let instanceURL = "instanceURL"
        static let username = "username"
        static let sessionId = "sessionId"
    }

    static let defaultInstance = "https://sousvide.myhosts.work"

    init() {
        let saved = UserDefaults.standard.string(forKey: Keys.instanceURL) ?? Self.defaultInstance
        let url = URL(string: saved) ?? URL(string: Self.defaultInstance)!
        client = APIClient(baseURL: url)
    }

    var instanceURLString: String {
        defaults.string(forKey: Keys.instanceURL) ?? Self.defaultInstance
    }

    var savedUsername: String {
        defaults.string(forKey: Keys.username) ?? ""
    }

    /// Al arrancar: si hay token de refresco, la sesión se restablece sola.
    func restore() async {
        isRestoring = true
        defer { isRestoring = false }
        guard KeychainStore.loadRefreshToken() != nil else { return }
        do {
            let response = try await client.restoreSession()
            user = response.user
            if let sessionId = response.session?.id {
                defaults.set(sessionId, forKey: Keys.sessionId)
            }
        } catch {
            user = nil
        }
    }

    /// Valida que la dirección sea una instancia de sousvide y firma la sesión.
    func login(instance: String, username: String, password: String) async throws -> InstanceInfo {
        let normalized = Self.normalizeInstance(instance)
        guard let url = URL(string: normalized) else {
            throw SousVideError.transport("La dirección de la instancia no es válida.")
        }
        await client.setBaseURL(url)
        let info = try await client.fetchInstance()
        let response = try await client.login(
            username: username,
            password: password,
            deviceName: UIDevice.current.name
        )
        defaults.set(normalized, forKey: Keys.instanceURL)
        defaults.set(username, forKey: Keys.username)
        if let sessionId = response.session?.id {
            defaults.set(sessionId, forKey: Keys.sessionId)
        }
        user = response.user
        return info
    }

    func logout() async {
        let sessionId = defaults.string(forKey: Keys.sessionId)
        await client.logout(sessionId: sessionId)
        defaults.removeObject(forKey: Keys.sessionId)
        user = nil
    }

    /// Renueva el token de acceso si le toca, en momentos muertos
    /// (volver a primer plano): así la siguiente petición no paga la
    /// renovación dentro de su propia tarea.
    func renewSessionIfNeeded() async {
        guard user != nil else { return }
        await client.renewAccessTokenIfNeeded()
    }

    /// Acepta "sousvide.myhosts.work", con o sin esquema y barra final.
    static func normalizeInstance(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") {
            text = "https://" + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
}
