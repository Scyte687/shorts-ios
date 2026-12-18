import SwiftUI

/// La raíz: sesión de sousvide primero (sin ella no hay fuente de
/// YouTube) y, dentro, las pestañas con el selector de fuente
/// flotando arriba: YouTube o Instagram, la misma app para las dos.
struct RootView: View {
    @EnvironmentObject private var session: SessionStore

    @State private var youtube: YouTubeShortsSource?
    @State private var instagram = InstagramShortsSource()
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
        TabView {
            pagerTab(source: activeIsYouTube ? youtube : instagram, mode: .feed)
                .tabItem { Label("Para ti", systemImage: "play.fill") }

            pagerTab(source: activeIsYouTube ? youtube : instagram, mode: .following)
                .tabItem { Label("Siguiendo", systemImage: "person.2.fill") }

            if activeIsYouTube {
                SearchShortsView(source: youtube)
                    .tabItem { Label("Buscar", systemImage: "magnifyingglass") }
            }

            SettingsView()
                .tabItem { Label("Ajustes", systemImage: "gearshape.fill") }
        }
        .tint(.white)
    }

    /// Una pestaña de pager con el selector de fuente flotando
    /// arriba en el centro (la pestaña de Ajustes no lo lleva).
    private func pagerTab(source: ShortSource, mode: ShortsFeedModel.Mode) -> some View {
        ZStack {
            ShortsPagerView(source: source, mode: mode)
                .id(source.id + "." + modeKey(mode))
            VStack {
                sourcePicker
                Spacer()
            }
        }
    }

    private func modeKey(_ mode: ShortsFeedModel.Mode) -> String {
        switch mode {
        case .feed: return "feed"
        case .following: return "following"
        case .search(let query): return "search.\(query)"
        }
    }

    private var sourcePicker: some View {
        HStack(spacing: 4) {
            sourceChip(id: "youtube", title: "YouTube", icon: "play.rectangle.fill")
            sourceChip(id: "instagram", title: "Instagram", icon: "camera.fill")
        }
        .padding(4)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.top, 8)
    }

    private func sourceChip(id: String, title: String, icon: String) -> some View {
        let isActive = activeSourceID == id
        return Button {
            activeSourceID = id
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(isActive ? .black : .white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isActive ? Color.white : Color.clear, in: Capsule())
        }
    }
}
