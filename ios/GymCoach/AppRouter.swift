import Observation

enum AppTab: Hashable {
    case today
    case log
    case block
    case progress
    case coach

    /// The web section a web tab opens on.
    var section: WebSection? {
        switch self {
        case .today, .log, .progress: nil
        case .block: .block
        case .coach: .coach
        }
    }
}

/// A screen of the web app, by the `data-tab` of its nav button.
enum WebSection: String {
    case today
    case workout
    case block
    case progress
    case coach
    case journal
    case health
    case settings

    var tab: AppTab {
        switch self {
        case .block: .block
        case .progress: .progress
        case .today, .workout, .coach, .journal, .health, .settings: .coach
        }
    }
}

/// There is one web view, shared by the web tabs. Picking a web tab, or asking
/// for a web section, moves the web app to that section.
@MainActor
@Observable
final class AppRouter {
    struct WebRequest: Equatable {
        let section: WebSection
        let serial: Int
    }

    private(set) var tab: AppTab = .today
    private(set) var webRequest: WebRequest?

    func select(_ tab: AppTab) {
        guard tab != self.tab else { return }
        self.tab = tab
        if let section = tab.section { request(section) }
    }

    func open(_ section: WebSection) {
        tab = section.tab
        if section != .progress { request(section) }
    }

    /// Shows a web tab without moving the web app, for a page loaded directly.
    func reveal(_ tab: AppTab) {
        self.tab = tab
    }

    private func request(_ section: WebSection) {
        webRequest = WebRequest(section: section, serial: (webRequest?.serial ?? 0) + 1)
    }
}
