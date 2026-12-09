/// What a window's terminal area shows: its sessions, or one of the sidebar menu's views
/// (`InterfaceElement.sidebarMenu`). Per window, not persisted; `AppStore.setWindowView` is the one writer.
public enum WindowView: String, Sendable, CaseIterable {
    case terminal
    case automations
    case usage
    case router

    /// The sidebar menu's rows, in order.
    public static let menuViews: [WindowView] = [.automations, .usage, .router]

    public var displayName: String {
        switch self {
        case .terminal: return "Terminal"
        case .automations: return "Automations"
        case .usage: return "Usage"
        case .router: return "Router"
        }
    }

    public var symbolName: String {
        switch self {
        case .terminal: return "terminal"
        case .automations: return "calendar.badge.clock"
        case .usage: return "chart.bar"
        case .router: return "arrow.triangle.branch"
        }
    }
}
