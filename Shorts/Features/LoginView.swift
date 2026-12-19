import SwiftUI

/// Inicio de sesión contra la instancia de sousvide: es la cuenta
/// que sostiene la reproducción, los comentarios, los «me gusta» y
/// las suscripciones de la fuente de YouTube. Instagram no entra
/// por aquí (su sesión vive en el puente).
struct LoginView: View {
    @EnvironmentObject private var session: SessionStore

    @State private var instance: String = SessionStore.defaultInstance
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var instanceInfo: InstanceInfo?

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: 44))
                    Text("Shorts")
                        .font(.largeTitle.weight(.bold))
                    Text("Tus shorts a pantalla completa: el feed de TubeHaus, el video de sousvide y los Reels de tu puente.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 48)

                VStack(spacing: 14) {
                    TextField("Instancia", text: $instance)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Usuario", text: $username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("Contraseña", text: $password)
                        .textContentType(.password)
                }
                .textFieldStyle(.roundedBorder)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Button {
                    Task { await signIn() }
                } label: {
                    if isWorking {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Iniciar sesión")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isWorking || username.isEmpty || password.isEmpty || instance.isEmpty)

                if let instanceInfo {
                    Text("Instancia sousvide v\(instanceInfo.version) · modo \(instanceInfo.access == "private" ? "privado" : "público")")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(24)
        }
        .onAppear {
            instance = session.instanceURLString
            username = session.savedUsername
        }
    }

    private func signIn() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            instanceInfo = try await session.login(
                instance: instance,
                username: username,
                password: password
            )
        } catch let error as SousVideError {
            errorMessage = error.userMessage
        } catch {
            // P1 (v0.1.4): sin el localizedDescription crudo.
            errorMessage = "No se pudo iniciar sesión. Inténtalo de nuevo."
        }
    }
}
