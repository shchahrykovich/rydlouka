import ClaudeUsage
import Observation

/// The place in one window's Usage.
@MainActor @Observable
final class UsageNavigation {
    enum Tab: String, CaseIterable {
        case sessions = "Sessions", tools = "Tools", limits = "Limits"
    }

    enum SessionTab: String, CaseIterable {
        case summary = "Summary", timeline = "Timeline", context = "Context", transcript = "Transcript"
    }

    var tab = Tab.sessions
    var period = UsagePeriod.today
    /// nil stands for all configurations.
    var configuration: String? = ClaudeConfiguration.defaultID
    var query = ""
    var sort = UsageSort()
    /// The opened session.
    var session: UsageSession?
    var sessionTab = SessionTab.summary
    /// The opened row of Tools.
    var tool: String?

    func open(_ session: UsageSession) {
        self.session = session
        sessionTab = .summary
        tab = .sessions
    }

    func showLimits(of configuration: String) {
        session = nil
        tool = nil
        tab = .limits
        self.configuration = configuration
    }

    /// False when there is no step to go back.
    func goBack() -> Bool {
        if session != nil {
            session = nil
        } else if tab == .tools, tool != nil {
            tool = nil
        } else {
            return false
        }
        return true
    }
}
