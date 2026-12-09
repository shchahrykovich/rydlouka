/// An item in the window's bottom status bar (`InterfaceElement.statusBar`). A new item is a case here plus
/// its rendering in the app's `WindowContentView+StatusBar.swift`.
public enum StatusBarItem: String, Sendable, CaseIterable {
    /// The sessions and companions in the window, display only.
    case sessionCount

    public enum Placement: Sendable { case leading, trailing }

    public var placement: Placement {
        switch self {
        case .sessionCount: return .trailing
        }
    }

    public var symbolName: String {
        switch self {
        case .sessionCount: return "terminal"
        }
    }

    public var help: String {
        switch self {
        case .sessionCount: return "Sessions and companions in this window"
        }
    }

    /// The items at one end of the bar, in declaration order.
    public static func items(at placement: Placement) -> [StatusBarItem] {
        allCases.filter { $0.placement == placement }
    }

    public static func sessionCountLabel(_ count: Int) -> String {
        count == 1 ? "1 session" : "\(count) sessions"
    }
}
