import Foundation

/// What a window's terminal area shows: its sessions, one of the sidebar menu's views (`InterfaceElement.sidebarMenu`),
/// or a channel or a folder of a workspace. Per window, not persisted; `AppStore+WindowView.swift` writes it.
public enum WindowView: String, Sendable, CaseIterable {
    case terminal
    case chat
    case automations
    case usage
    case router
    case folder

    /// The sidebar menu's rows, in order.
    public static let menuViews: [WindowView] = [.chat, .automations, .usage, .router]

    /// What `window.view` takes: a folder needs a name, so `folder.show` opens it.
    public static let commandViews: [WindowView] = allCases.filter { $0 != .folder }

    public var displayName: String {
        switch self {
        case .terminal: return "Terminal"
        case .chat: return "general"
        case .automations: return "Automations"
        case .usage: return "Usage"
        case .router: return "Router"
        case .folder: return "Folder"
        }
    }

    public var symbolName: String {
        switch self {
        case .terminal: return "terminal"
        case .chat: return "number"
        case .automations: return "calendar.badge.clock"
        case .usage: return "chart.bar"
        case .router: return "arrow.triangle.branch"
        case .folder: return "folder"
        }
    }
}

/// The chat a window shows; `workspace` is nil for the common one.
public struct ShownChat: Equatable, Sendable {
    public let number: Int
    public let workspace: UUID?

    public static let common = ShownChat(number: ChatChannel.commonNumber, workspace: nil)

    public init(number: Int, workspace: UUID?) {
        self.number = number
        self.workspace = workspace
    }
}
