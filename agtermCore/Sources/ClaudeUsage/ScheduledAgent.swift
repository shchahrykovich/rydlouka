import Foundation

/// The command line of Claude Code or Codex for a job that runs with nobody at the keyboard.
public struct ScheduledAgent: Equatable, Sendable {
    public enum Program: String, Sendable { case claude, codex }

    /// The variable with the file that the hooks of Claude Code write to.
    public static let eventsVariable = "RYDLOUKA_RUN_EVENTS"
    /// What Claude Code in a terminal gets besides: full-screen it leaves only its last screen for the log.
    public static let terminalVariables = ["CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN": "1"]

    public let program: Program
    public let prompt: String
    public let model: String?
    public let permissionMode: String?
    public let arguments: [String]
    /// How the app's command line tool is called.
    public let cli: String
    public let job: String

    public init(program: Program, job: String, prompt: String, model: String?, permissionMode: String?, arguments: [String], cli: String) {
        self.program = program
        self.job = job
        self.prompt = prompt
        self.model = model
        self.permissionMode = permissionMode
        self.arguments = arguments
        self.cli = cli
    }

    /// A new session id for the run; nil when the agent makes its own or the job's arguments choose one.
    public func newSession() -> String? {
        let taken = ["--session-id", "--resume", "-r", "--continue", "-c", "--fork-session"]
        guard program == .claude, !arguments.contains(where: { argument in taken.contains { argument == $0 || argument.hasPrefix($0 + "=") } })
        else { return nil }
        return UUID().uuidString.lowercased()
    }

    /// Without a terminal: it prints its answer and ends.
    public func printing(session: String?) -> [String] {
        switch program {
        case .claude: ["claude", "-p"] + options(session) + ["--", prompt]
        case .codex: ["codex", "exec"] + (model.map { ["--model", $0] } ?? []) + arguments + ["--", prompt]
        }
    }

    /// Claude Code in a terminal that the user can open while it works. Its hooks tell when the work is done.
    public func inTerminal(session: String?) -> [String] {
        ["claude"] + options(session) + ["--disallowedTools", "AskUserQuestion", "--settings", Self.hooks, "--", prompt]
    }

    private func options(_ session: String?) -> [String] {
        var words = session.map { ["--session-id", $0] } ?? []
        if let model { words += ["--model", model] }
        if let permissionMode { words += ["--permission-mode", permissionMode] }
        if !arguments.contains("--append-system-prompt") { words += ["--append-system-prompt", rules] }
        return words + ["--allowedTools", "Bash(\(cli) automation message:*)", "Bash(\(cli) automation report:*)"] + arguments
    }

    private var rules: String {
        """
        You run as the automation "\(job)" of Rydlouka, a terminal app for macOS. Nobody watches, so nobody answers a question: do the task \
        with what you have. Your output is kept as the log of this run.
        - \(cli) automation message "TEXT" posts TEXT in the user's chat. Use it only for what the user must know or decide, once, in \
        the language of the task. Write plain text without $(...) or backticks.
        - When the task did not work out, run \(cli) automation report error "WHY". When it did and there is a short result worth \
        showing in the list of runs, run \(cli) automation report success "RESULT".
        """
    }

    private static let hooks: String = {
        func line(_ command: String) -> [[String: [[String: String]]]] { [["hooks": [["type": "command", "command": command]]]] }
        func input(_ name: String) -> String { "{ printf '\(name) '; tr -d '\\n'; printf '\\n'; } >> \"$\(eventsVariable)\"" }
        func plain(_ name: String) -> String { "printf '\(name)\\n' >> \"$\(eventsVariable)\"" }
        let hooks = ["UserPromptSubmit": line(plain("prompt")), "Stop": line(input("stop")), "PermissionRequest": line(input("asks")),
                     "PostToolUse": line(plain("works"))]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(["hooks": hooks])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }()

    /// The command that opens the session of a finished run again.
    public static func resume(_ session: String, configuration folder: String?) -> String {
        "env " + (folder.map { "CLAUDE_CONFIG_DIR=" + ClaudeConfiguration.quoted($0) } ?? "-u CLAUDE_CONFIG_DIR") + " claude --resume "
            + ClaudeConfiguration.quoted(session)
    }
}

/// What the hooks of a Claude Code in a terminal wrote, one line for each event.
public struct ScheduledAgentEvents: Equatable, Sendable {
    public enum Turn: Equatable, Sendable {
        case working
        /// Nobody is there to allow this.
        case asks(String)
        /// The turn ended, and these background tasks still work: a new turn begins when one is done.
        case waits([String])
        case done
    }

    /// Claude Code began its work. Before that a dialog can be in the way, such as the one about a new folder.
    public let hasStarted: Bool
    public let turn: Turn

    public init(_ text: String) {
        let lines = text.split(separator: "\n")
        hasStarted = lines.contains("prompt")
        // a hook writes its line in parts
        guard text.hasSuffix("\n"), let last = lines.last else {
            turn = .working
            return
        }
        let input = last.drop { $0 != " " }
        if last == "stop" || last.hasPrefix("stop ") {
            let tasks = (try? JSONDecoder().decode(Stop.self, from: Data(input.utf8)))?.tasks ?? []
            turn = tasks.isEmpty ? .done : .waits(tasks.map { "\($0.type ?? "task") \"\(TranscriptText.clip($0.description ?? "", 80))\"" })
        } else if last.hasPrefix("asks ") {
            let asked = try? JSONDecoder().decode(Permission.self, from: Data(input.utf8))
            let what = asked?.input?.command ?? asked?.input?.path
            turn = .asks([asked?.tool, what.map { TranscriptText.clip($0, 200) }].compactMap { $0 }.joined(separator: ": "))
        } else {
            turn = .working
        }
    }

    private struct Stop: Decodable {
        struct Task: Decodable {
            var type: String?
            var description: String?
        }
        var tasks: [Task]?
        enum CodingKeys: String, CodingKey { case tasks = "background_tasks" }
    }

    private struct Input: Decodable {
        var command: String?
        var path: String?
        enum CodingKeys: String, CodingKey {
            case command
            case path = "file_path"
        }
    }

    private struct Permission: Decodable {
        var tool: String?
        var input: Input?
        enum CodingKeys: String, CodingKey {
            case tool = "tool_name"
            case input = "tool_input"
        }
    }
}
