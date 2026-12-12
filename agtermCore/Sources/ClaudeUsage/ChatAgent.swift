import Foundation

/// Claude Code started in a terminal for a task from a chat. Its files sit in a folder of their own, so the session's
/// command is the same after a relaunch: it then resumes the Claude Code session instead of doing the task again.
public struct ChatAgent: Equatable, Sendable {
    /// The Claude Code session.
    public let session: UUID
    /// `<state>/chats/agents`.
    let root: URL
    let configuration: ClaudeConfiguration
    /// The command line tool that the agent and its hook call.
    let cli: String

    public init(session: UUID = UUID(), state: URL, configuration: ClaudeConfiguration, cli: String) {
        self.session = session
        self.configuration = configuration
        self.cli = cli
        root = state.appendingPathComponent("chats/agents", isDirectory: true)
    }

    /// Claude Code writes its session ids in lowercase.
    public var id: String { session.uuidString.lowercased() }

    var directory: URL { root.appendingPathComponent(id, isDirectory: true) }

    /// Writes the files and returns the program of the terminal session.
    public func prepare(task: String, rules: String, folder: String, others: [String]) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let files = try [("task.txt", Data(task.utf8)), ("rules.txt", Data(rules.utf8)),
                         ("settings.json", encoder.encode(Settings(hook: ClaudeConfiguration.quoted(cli) + " chat waits --hook"))),
                         ("start.sh", Data(script(folder: folder, others: others).utf8))]
        for (name, data) in files {
            let file = directory.appendingPathComponent(name)
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        return "/bin/sh " + ClaudeConfiguration.quoted(directory.appendingPathComponent("start.sh").path)
    }

    func script(folder: String, others: [String]) -> String {
        let quoted = ClaudeConfiguration.quoted
        var options = ["--append-system-prompt", "\"$(cat rules.txt)\"", "--settings", quoted(directory.appendingPathComponent("settings.json").path),
                       "--allowedTools", quoted("Bash(\(cli) chat send:*)"), quoted("Bash(\(cli) chat read:*)")]
        // no grant for the chat's copies of sent files: `chat send --file` copies any file there, and reading it back would skip the
        // question Claude Code asks before it reads outside the folder
        if !others.isEmpty { options += ["--add-dir"] + others.map(quoted) }
        let arguments = configuration.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if !arguments.isEmpty { options.insert(arguments, at: 0) }
        return """
        cd \(quoted(directory.path)) || exit 1
        set -- \(options.joined(separator: " "))
        if ls \(quoted(configuration.projects.path))/*/\(id).jsonl >/dev/null 2>&1; then
            set -- "$@" --resume \(id)
        else
            set -- "$@" --session-id \(id) -- "$(cat task.txt)"
        fi
        cd \(quoted(folder)) || exit 1
        exec \(configuration.shellCommand("\"$@\""))

        """
    }

    private struct Settings: Encodable {
        struct Matcher: Encodable { var hooks: [Hook] }
        struct Hook: Encodable {
            var type = "command"
            var command: String
        }
        var hooks: [String: [Matcher]]

        init(hook command: String) { hooks = ["PermissionRequest": [Matcher(hooks: [Hook(command: command)])]] }
    }
}
