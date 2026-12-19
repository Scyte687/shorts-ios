import SwiftUI

/// Ajustes: el encaje por defecto, el vínculo con TubeHaus (el
/// feed de Shorts) y la cuenta de sousvide.
struct SettingsView: View {
    @EnvironmentObject private var session: SessionStore
    @AppStorage("fillModeDefault") private var fillModeDefaultRaw = FillMode.fill.rawValue
    @AppStorage(PlaybackPreferences.formatPreferenceKey) private var formatPreference = "auto"
    @State private var showResetLearning = false
    /// ¿Hay semilla de Instagram guardada? Decide el texto del
    /// restablecer (con semilla vuelve a ella; sin semilla, a
    /// neutro). Se relee en cada aparición, como el resto.
    @State private var hasLearningSeed = AffinityStore.shared.hasSeed

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Al abrir un short", selection: $fillModeDefaultRaw) {
                        Text("Llenar la pantalla").tag(FillMode.fill.rawValue)
                        Text("Encajar completo").tag(FillMode.fit.rawValue)
                    }
                    Picker("Formato de video", selection: $formatPreference) {
                        Text("Automático").tag("auto")
                        Text("Compatible (H.264)").tag("compatible")
                        Text("Mejor calidad").tag("best")
                    }
                } header: {
                    Text("Reproducción")
                } footer: {
                    Text("«Llenar» recorta el video como en X, sin franjas. «Encajar» lo enseña entero sobre su propio fondo borroso. Puedes cambiarlo en cada video desde el riel de acciones.\n\nEl formato es el de sousvide: «Compatible (H.264)» fuerza la ruta segura de códecs (tope 1080p y el manifiesto directo al final de la escalera) — la salida para los shorts que no reproducen. «Mejor calidad» no capa nada: la variante más alta manda.")
                }

                Section {
                    Button(role: .destructive) {
                        showResetLearning = true
                    } label: {
                        Text(hasLearningSeed
                            ? "Restablecer aprendizaje (vuelve a tus gustos de Instagram)"
                            : "Restablecer aprendizaje")
                    }
                } header: {
                    Text("Aprendizaje")
                } footer: {
                    Text(hasLearningSeed
                        ? "La app aprende en el propio dispositivo qué canales y temas te gustan (me gusta, guardados y cuánto ves de cada short) y con eso mezcla el «Siguiendo» y ordena el «Para ti». Nada de esto sale del teléfono. Restablecer borra lo aprendido en la app y vuelve a la semilla de tus gustos de Instagram."
                        : "La app aprende en el propio dispositivo qué canales y temas te gustan (me gusta, guardados y cuánto ves de cada short) y con eso mezcla el «Siguiendo» y ordena el «Para ti». Nada de esto sale del teléfono. Restablecer borra lo aprendido y vuelve a neutro.")
                }
                .confirmationDialog(
                    "¿Restablecer el aprendizaje?",
                    isPresented: $showResetLearning,
                    titleVisibility: .visible
                ) {
                    Button(hasLearningSeed
                        ? "Volver a mis gustos de Instagram"
                        : "Borrar lo aprendido", role: .destructive) {
                        AffinityStore.shared.reset()
                        hasLearningSeed = AffinityStore.shared.hasSeed
                    }
                    Button("Cancelar", role: .cancel) {}
                } message: {
                    Text(hasLearningSeed
                        ? "Se borra lo aprendido en la app y la afinidad vuelve a la semilla de tu historial de Instagram."
                        : "Se borran todas las puntuaciones de canales y temas aprendidas en la app.")
                }
                .onAppear { hasLearningSeed = AffinityStore.shared.hasSeed }

                TubeHausPairingSection()

                Section("Cuenta de sousvide") {
                    LabeledContent("Instancia", value: session.instanceURLString)
                    if let user = session.user {
                        LabeledContent("Usuario", value: user.shownName)
                    }
                    Button("Cerrar sesión", role: .destructive) {
                        Task { await session.logout() }
                    }
                }

                Section("Acerca de") {
                    LabeledContent(
                        "Versión",
                        value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                    )
                    Text("Shorts se alimenta de tus servidores: el feed sale de TubeHaus, y la reproducción y los comentarios de sousvide.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Ajustes")
        }
    }
}

/// El vínculo con TubeHaus: el emparejamiento de apps (start →
/// Enrique aprueba en su navegador → poll adopta el token de 30
/// días), el mismo flujo que usa la app TubeHaus Music.
private struct TubeHausPairingSection: View {
    private let client = TubeHausClient()

    @State private var pairedUser: String?
    @State private var isPaired = false
    @State private var pendingCode: String?
    @State private var pendingPath: String?
    @State private var statusText: String?
    @State private var isWorking = false

    private var pairedStatusText: String {
        if let pairedUser {
            return "Vinculado como \(pairedUser)"
        }
        return "Vinculado"
    }

    private var pendingURL: URL? {
        guard let pendingPath else { return nil }
        return URL(string: pendingPath, relativeTo: TubeHausClient.baseURL)?.absoluteURL
    }

    var body: some View {
        Section {
            if isPaired {
                pairedBranch
            } else if pendingPath != nil {
                pendingBranch
            } else {
                unpairedBranch
            }
            if let statusText {
                Text(statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("TubeHaus (el feed de Shorts)")
        } footer: {
            Text("El «Para ti» de YouTube sale del motor de Shorts de TubeHaus. Sin vínculo, el feed cae al de sousvide y la app sigue funcionando.")
        }
        .onAppear {
            pairedUser = TubeHausClient.storedUser
            isPaired = TubeHausClient.loadToken() != nil
        }
    }

    @ViewBuilder
    private var pairedBranch: some View {
        LabeledContent("Estado", value: pairedStatusText)
        Button("Desvincular", role: .destructive) {
            TubeHausClient.clearToken()
            isPaired = false
            pairedUser = nil
            statusText = nil
        }
    }

    @ViewBuilder
    private var pendingBranch: some View {
        Text("Aprueba el acceso en tu navegador: abre el enlace y acepta el emparejamiento de «Shorts».")
        if let pendingURL {
            Link(pendingURL.absoluteString, destination: pendingURL)
                .font(.footnote)
        }
        if let pendingCode {
            LabeledContent("Código", value: pendingCode)
        }
        HStack {
            ProgressView()
            Text("Esperando la aprobación…")
                .foregroundStyle(.secondary)
        }
        Button("Cancelar", role: .cancel) {
            pendingCode = nil
            pendingPath = nil
            statusText = nil
        }
    }

    @ViewBuilder
    private var unpairedBranch: some View {
        Button("Vincular con TubeHaus") {
            Task { await startPairing() }
        }
        .disabled(isWorking)
    }

    private func startPairing() async {
        isWorking = true
        statusText = nil
        defer { isWorking = false }
        do {
            let start = try await client.pairStart(name: "Shorts")
            pendingCode = start.code
            pendingPath = start.path
            await poll(code: start.code)
        } catch {
            statusText = ShortsFeedModel.message(for: error)
        }
    }

    private func poll(code: String) async {
        // Sondeo tranquilo mientras el formulario vive: la
        // aprobación es un gesto suyo en el navegador.
        for _ in 0..<60 {
            guard pendingCode == code else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard pendingCode == code else { return }
            do {
                switch try await client.pairPoll(code: code) {
                case .waiting:
                    continue
                case .expired:
                    pendingCode = nil
                    pendingPath = nil
                    statusText = "El código expiró sin aprobarse. Vuelve a intentarlo."
                    return
                case .paired(let token, let user):
                    TubeHausClient.saveToken(token, user: user)
                    isPaired = true
                    pairedUser = user
                    pendingCode = nil
                    pendingPath = nil
                    statusText = "Vinculado. El «Para ti» ya sale de TubeHaus."
                    return
                }
            } catch {
                continue
            }
        }
        if pendingCode == code {
            pendingCode = nil
            pendingPath = nil
            statusText = "Se acabó la espera sin aprobación. Vuelve a intentarlo."
        }
    }
}
