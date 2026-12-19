import SwiftUI

/// La raíz: sesión de sousvide primero (sin ella no hay fuente de
/// YouTube) y, dentro, las pestañas. Desde v0.1.10 la única fuente
/// es YouTube. Todo el cromo — la barra de pestañas — se
/// auto-oculta tras ~3 s de reproducción (ítem 12, ver
/// `ChromeController`), y el toast de descargas se enseña aquí.
struct RootView: View {
    @EnvironmentObject private var session: SessionStore

    @State private var youtube: YouTubeShortsSource?
    @StateObject private var chrome = ChromeController()
    @StateObject private var downloads = DownloadCenter()
    @State private var selectedTab = 0

    var body: some View {
        Group {
            if session.isRestoring {
                splash
            } else if session.user == nil {
                LoginView()
            } else if let youtube {
                main(youtube: youtube)
            } else {
                splash
            }
        }
        .task {
            if youtube == nil {
                youtube = YouTubeShortsSource(client: session.client)
            }
        }
    }

    private var splash: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ProgressView().tint(.white)
        }
    }

    private func main(youtube: YouTubeShortsSource) -> some View {
        let source: ShortSource = youtube
        return ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                PagerHostView(source: source, mode: .feed)
                    .id(source.id + ".feed")
                    .tabItem { Label("Para ti", systemImage: "play.fill") }
                    .tag(0)

                PagerHostView(source: source, mode: .following)
                    .id(source.id + ".following")
                    .tabItem { Label("Siguiendo", systemImage: "person.2.fill") }
                    .tag(1)

                SearchShortsView(source: youtube)
                    .tabItem { Label("Buscar", systemImage: "magnifyingglass") }
                    .tag(2)

                SavedShortsView(source: source)
                    .id(source.id + ".saved")
                    .tabItem { Label("Guardados", systemImage: "bookmark.fill") }
                    .tag(3)

                SettingsView()
                    .tabItem { Label("Ajustes", systemImage: "gearshape.fill") }
                    .tag(4)
            }
            .tint(.white)
            .toolbar(chrome.visible ? .visible : .hidden, for: .tabBar)
            .animation(.easeInOut(duration: 0.25), value: chrome.visible)
            .onChange(of: selectedTab) { _, tab in
                // Fuera de los pagers no hay nada que esconder:
                // cromo fijo. La raíz es la ÚNICA que declara el
                // contexto de pestaña (P2 de v0.1.4).
                chrome.setPagerContext(tab == 0 || tab == 1)
            }

            if let toast = downloads.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.78), in: Capsule())
                        .padding(.bottom, 108)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .environmentObject(chrome)
        .environmentObject(downloads)
    }
}
