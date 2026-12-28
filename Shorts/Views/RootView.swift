import SwiftUI

/// La raíz: sesión de sousvide primero (sin ella no hay fuente de
/// YouTube) y, dentro, las pestañas. El selector de fuente es una
/// cabecera FIJA sobre todo el TabView (ítem 6): dos burbujas solo
/// con el logo de cada plataforma (ítem 11), pegadas al borde
/// físico superior (área segura ignorada, v0.1.2 P1-4) y visibles
/// en todas las pestañas. Todo el cromo — selector y barra de
/// pestañas — se auto-oculta tras ~3 s de reproducción (ítem 12,
/// ver `ChromeController`).
///
/// v0.1.11/12: vuelve la fuente Instagram (PuenteReels) con sus
/// pestañas Para ti / Siguiendo / Ajustes; permite leer comentarios
/// y dar/quitar me gusta. Buscar y Guardados siguen siendo solo de
/// YouTube (el puente no tiene búsqueda ni guardados).
struct RootView: View {
    @EnvironmentObject private var session: SessionStore

    @State private var youtube: YouTubeShortsSource?
    @State private var instagram = InstagramShortsSource()
    @StateObject private var chrome = ChromeController()
    @StateObject private var downloads = DownloadCenter()
    @AppStorage("activeSourceID") private var activeSourceID = "youtube"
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

    private var activeIsYouTube: Bool { activeSourceID != "instagram" }

    private func main(youtube: YouTubeShortsSource) -> some View {
        let source: ShortSource = activeIsYouTube ? youtube : instagram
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

                if activeIsYouTube {
                    SearchShortsView(source: youtube)
                        .tabItem { Label("Buscar", systemImage: "magnifyingglass") }
                        .tag(2)
                }

                if activeIsYouTube {
                    SavedShortsView(source: source)
                        .id(source.id + ".saved")
                        .tabItem { Label("Guardados", systemImage: "bookmark.fill") }
                        .tag(3)
                }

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
            .onChange(of: activeSourceID) { _, _ in
                // Buscar (2) y Guardados (3) solo existen en
                // YouTube: si el cambio de fuente ocurre ahí, se
                // vuelve a «Para ti» para no quedar en una
                // pestaña sin vista.
                if selectedTab == 2 || selectedTab == 3 {
                    selectedTab = 0
                }
            }

            sourcePicker
                // P1-4 (v0.1.2): pegado al borde FÍSICO superior.
                // Sin esto, el ZStack lo coloca dentro del área
                // segura y «flota» bajo la hora con un hueco
                // grande; con el área segura superior ignorada y
                // un padding fijo pequeño queda arriba del todo,
                // en todas las pestañas.
                .ignoresSafeArea(edges: .top)
                .opacity(chrome.visible ? 1 : 0)
                .allowsHitTesting(chrome.visible)
                .animation(.easeInOut(duration: 0.25), value: chrome.visible)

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

    // MARK: - Selector de fuente (solo logos, ítem 11)

    private var sourcePicker: some View {
        HStack(spacing: 4) {
            sourceChip(id: "youtube", icon: "play.rectangle.fill")
            sourceChip(id: "instagram", icon: "camera.fill")
        }
        .padding(4)
        .background(.ultraThinMaterial, in: Capsule())
        // Desde el borde físico (el área segura superior se
        // ignora en el sitio donde se coloca): fijo y pequeño.
        .padding(.top, 12)
    }

    private func sourceChip(id: String, icon: String) -> some View {
        let isActive = activeSourceID == id
        return Button {
            activeSourceID = id
        } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(isActive ? .black : .white)
                .frame(width: 38, height: 30)
                .background(isActive ? Color.white : Color.clear, in: Capsule())
        }
        .accessibilityLabel(id == "youtube" ? "YouTube" : "Instagram")
    }
}
