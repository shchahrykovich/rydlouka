import agtermCore
import Foundation
import os

private let logger = Logger(subsystem: "com.umputun.agterm", category: "SshProgram")

extension SettingsModel {
    private static var sshState: URL?

    /// prepareLaunch writes what must be in place before the first surface or child process: the ghostty config, and PATH
    /// with the chosen ssh first, which every child inherits.
    static func prepareLaunch(_ settings: AppSettings, state: URL) {
        _ = writeGhosttyConfig(settings)
        sshState = state
        link(settings.sshProgram)
        setenv("PATH", SshProgram.path(ProcessInfo.processInfo.environment["PATH"], in: state), 1)
    }

    /// setSshProgram applies to connections made from now on; an open one keeps the ssh it runs.
    func setSshProgram(_ program: String?) {
        if Self.link(program) { saveSshProgram(program) }
    }

    @discardableResult
    private static func link(_ program: String?) -> Bool {
        guard let sshState else { return false }
        do {
            try SshProgram.choose(program, in: sshState)
            return true
        } catch {
            logger.error("cannot choose the ssh program: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
