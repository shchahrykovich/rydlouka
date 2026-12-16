import agtermCore
import AppKit

/// Stops the pages and terminal apps that nobody uses, and reads what a session runs when one is made of it.
@MainActor
final class ResourceMonitor {
    static let shared = ResourceMonitor()
    private static let tick: TimeInterval = 30

    private weak var library: WindowLibrary?
    private var foreground: ZmxForegroundResolver?
    private var timer: Timer?

    func start(library: WindowLibrary, foreground: ZmxForegroundResolver?) {
        self.library = library
        self.foreground = foreground
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopIdle() }
        }
        timer.tolerance = Self.tick / 3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopIdle() {
        guard let library else { return }
        for window in library.openIDs() {
            guard let store = library.store(for: window) else { continue }
            store.stopIdleResources(inUse: Self.shownSessions(of: store, in: window))
        }
    }

    /// The sessions a window has on the screen; none while it is minimized, fully covered or the display is off.
    private static func shownSessions(of store: AppStore, in window: WindowInfo.ID) -> Set<UUID> {
        guard WindowRegistry.shared.isOnScreen(window) else { return [] }
        let dashboard = DashboardControllerRegistry.shared.controller(for: window)
        if let dashboard, dashboard.isOpen { return Set(dashboard.members.map(\.session)) }
        guard store.windowView == .terminal else { return [] }
        return Set([store.selectedSessionID].compactMap(\.self))
    }

    /// The program in the session's main pane, as a shell line, and the folder it runs in; nil at a shell prompt.
    func program(of session: Session) -> (line: String, directory: String)? {
        guard let view = session.surface as? GhosttySurfaceView else { return nil }
        let shell = ZmxLaunch.passwordDatabaseLoginShell().map { ($0 as NSString).lastPathComponent }
        guard let observed = ForegroundProcess.observed(for: view, shellBasename: shell, zmxResolver: foreground),
              case .program(let arguments) = observed.foreground else { return nil }
        return (CommandRestore.shellQuotedLine(arguments), ForegroundProcess.workingDirectory(of: observed.pid) ?? session.effectiveCwd)
    }
}
