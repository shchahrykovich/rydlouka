import Foundation

/// The shell and PATH that the user knows from a terminal. launchd gives a program `/usr/bin:/bin:/usr/sbin:/sbin`, without `claude`, `node`
/// or Homebrew, so the login shell is asked, as editors do. Its answer is kept for ten minutes.
final class RunEnvironment: @unchecked Sendable {
    static let keep: TimeInterval = 600
    private static let marker = "__RYDLOUKA_PATH__="
    private static let base = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    let shell: String
    /// The folder with the app's command line tool, first in the PATH.
    private let tools: String?
    private let variables: [String: String]
    private let fixedPath: String?
    private let lock = NSLock()
    private var kept: (path: String, at: Date)?

    /// `path` is for tests.
    init(_ variables: [String: String] = ProcessInfo.processInfo.environment, tools: String?, path: String? = nil) {
        // a Claude Code or terminal session that started the app has nothing to do with the runs
        self.variables = variables.filter { key, _ in !["CLAUDE", "AGTERM_", "RYDLOUKA_", "GHOSTTY_", "ZMX_", "XPC_"].contains { key.hasPrefix($0) } }
        self.tools = tools
        fixedPath = path
        shell = variables["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_shell) } ?? "/bin/zsh"
    }

    var path: String {
        lock.withLock {
            if let fixedPath { return fixedPath }
            if let kept, Date().timeIntervalSince(kept.at) < Self.keep { return kept.path }
            // an interactive login shell reads every file where an installer adds its folder
            let answer = RunProgram.output([shell, "-l", "-i", "-c", "printf '\\n\(Self.marker)%s\\n' \"$PATH\""], environment: variables)
            let path = Self.path(fromShell: answer, home: NSHomeDirectory(), tools: tools)
            kept = (path, Date())
            return path
        }
    }

    static func path(fromShell answer: String?, home: String, tools: String?) -> String {
        let line = answer?.split(separator: "\n").last { $0.hasPrefix(marker) }
        let found = line?.dropFirst(marker.count).split(separator: ":").map(String.init) ?? []
        var folders: [String] = []
        for folder in [tools].compactMap({ $0 }) + found + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + base
        where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders.joined(separator: ":")
    }

    /// The variables of a run: those of the scheduler, then `added`.
    func environment(path: String, _ added: [String: String]) -> [String: String] {
        var all = variables
        all["PATH"] = path
        all["SHELL"] = shell
        if all["LANG"] == nil { all["LANG"] = "en_US.UTF-8" }
        return all.merging(added) { $1 }
    }
}
