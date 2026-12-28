import SwiftUI

/// La raíz: sesión de sousvide primero (sin ella no hay fuente de
/// YouTube) y, dentro, las vistas de la app. El selector de fuente
/// es una cabecera FIJA sobre todo el contenido (ítem 6): dos
/// burbujas solo con el logo de cada plataforma (ítem 11), pegadas
/// al borde físico superior. Todo el cromo — selector, riel de
/// acciones y navegación — se auto-oculta tras ~3 s de reproducción.
///
/// v0.1.13: la barra inferior del sistema (Para ti / Siguiendo /
/// Ajustes) desaparece; sus botones pasan al riel derecho del pager
/// y se ocultan con el cromo. En pantallas sin pager (Ajustes,
/// Buscar, Guardados) queda un riel lateral compacto para volver.
struct RootView: View {
    @EnvironmentObject private var session: SessionStore

    @State private var youtube: YouTubeShortsSource?
    @State private var instagram = InstagramShortsSource()
    @StateObject private var chrome = ChromeController()
    @StateObject private var downloads = DownloadCenter()
    @StateObject private var navigation = AppNavigation()
    @AppStorage("activeSourceID") private var activeSourceID = "youtube"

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
            Group {
                switch navigation.selectedTab {
                case AppTab.following.rawValue:
                    PagerHostView(source: source, mode: .following)
                        .id(source.id + ".following")
                case AppTab.search.rawValue where activeIsYouTube:
                    SearchShortsView(source: youtube)
                case AppTab.saved.rawValue where activeIsYouTube:
                    SavedShortsView(source: source)
                        .id(source.id + ".saved")
                case AppTab.settings.rawValue:
                    SettingsView()
                default:
                    PagerHostView(source: source, mode: .feed)
                        .id(source.id + ".feed")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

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

            if navigation.selectedTab >= AppTab.search.rawValue {
                screenNavigationRail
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
        .environmentObject(navigation)
        .onAppear {
            navigation.configure(isYouTube: activeIsYouTube)
            chrome.setPagerContext(navigation.selectedTab == AppTab.feed.rawValue
                || navigation.selectedTab == AppTab.following.rawValue)
        }
        .onChange(of: navigation.selectedTab) { _, tab in
            // Fuera de los pagers no hay nada que esconder:
            // cromo fijo. La raíz es la ÚNICA que declara el
            // contexto de pestaña (P2 de v0.1.4).
            chrome.setPagerContext(tab == AppTab.feed.rawValue
                || tab == AppTab.following.rawValue)
        }
        .onChange(of: activeSourceID) { _, _ in
            // Buscar (2) y Guardados (3) solo existen en
            // YouTube: configure vuelve a «Para ti» si la
            // pestaña actual no aplica a la fuente nueva.
            navigation.configure(isYouTube: activeIsYouTube)
        }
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

    // MARK: - Navegación lateral en pantallas sin pager

    private var screenNavigationRail: some View {
        VStack(spacing: 8) {
            ForEach(navigation.tabs) { tab in
                let active = navigation.selectedTab == tab.rawValue
                Button {
                    navigation.select(tab)
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 17, weight: .semibold))
                        Text(tab.title)
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(active ? Color.black : Color.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(active ? Color.white : Color.clear, in: Capsule())
                }
                .accessibilityLabel(tab.title)
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: Capsule())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, 10)
        .padding(.top, 70)
    }
}
