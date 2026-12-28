import SwiftUI

/// Las pestañas de la app. La navegación ya no vive en la barra
/// inferior del sistema: sus botones se dibujan en el riel derecho
/// del pager (se auto-ocultan con el cromo) y, en las pantallas que
/// no son pager, en un riel lateral compacto.
enum AppTab: Int, Identifiable, Equatable {
    case feed = 0
    case following = 1
    case search = 2
    case saved = 3
    case settings = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .feed: return "Para ti"
        case .following: return "Siguiendo"
        case .search: return "Buscar"
        case .saved: return "Guardados"
        case .settings: return "Ajustes"
        }
    }

    var icon: String {
        switch self {
        case .feed: return "play.fill"
        case .following: return "person.2.fill"
        case .search: return "magnifyingglass"
        case .saved: return "bookmark.fill"
        case .settings: return "gearshape.fill"
        }
    }

    static let youtubeTabs: [AppTab] = [.feed, .following, .search, .saved, .settings]
    static let instagramTabs: [AppTab] = [.feed, .following, .settings]
}

@MainActor
final class AppNavigation: ObservableObject {
    @Published var selectedTab: Int = AppTab.feed.rawValue
    @Published private(set) var tabs: [AppTab] = AppTab.youtubeTabs

    func configure(isYouTube: Bool) {
        let next = isYouTube ? AppTab.youtubeTabs : AppTab.instagramTabs
        if tabs != next {
            tabs = next
        }
        if !next.contains(where: { $0.rawValue == selectedTab }) {
            selectedTab = AppTab.feed.rawValue
        }
    }

    func select(_ tab: AppTab) {
        guard tabs.contains(tab) else { return }
        selectedTab = tab.rawValue
    }
}
