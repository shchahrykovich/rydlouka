import Foundation

/// What runs, where, and when.
public struct AutomationJob: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// A command for the user's shell.
        case shell
        /// Claude Code with a prompt.
        case claude
        /// Codex with a prompt.
        case codex
    }

    public static let defaultTimeout = 3600
    static let maxTimeout = 7 * 24 * 3600

    /// `weekly-deps-check`: how the user calls the job, `@weekly-deps-check` in a chat.
    public var id: String
    public var schedule: String
    public var kind: Kind
    /// Of a shell job.
    public var command: String?
    /// Of a claude or codex job.
    public var prompt: String?
    public var model: String?
    /// Of a claude job: `acceptEdits`.
    public var permissionMode: String?
    /// More arguments of claude or codex, before the prompt.
    public var args: [String]
    /// The absolute path of the folder it runs in.
    public var dir: String
    public var env: [String: String]
    /// A variable and the name of the secret it gets: `GH_TOKEN`: `github-token`.
    public var secretEnv: [String: String]
    /// In seconds. A monitor has no limit.
    public var timeout: Int
    public var enabled: Bool
    /// Runs once when the Mac wakes after a time it missed.
    public var catchUp: Bool
    /// Of a monitor.
    public var restart: AutomationRestart?
    /// Why the job exists.
    public var note: String
    /// When the job was saved or turned on. Times before it are never caught up.
    public var updatedAt: TimeInterval?
    /// Set by `automation.icon` only: images in `IconStore`, for the normal state.
    public var icon: RowIcon?
    /// The folder of the Automations list the job is shown in, not `dir`. Set by `automation.folder` only.
    public var folder: String?

    public init(id: String, schedule: String, kind: Kind, command: String? = nil, prompt: String? = nil, model: String? = nil,
                permissionMode: String? = nil, args: [String] = [], dir: String, env: [String: String] = [:], secretEnv: [String: String] = [:],
                timeout: Int = AutomationJob.defaultTimeout, enabled: Bool = true, catchUp: Bool = true, restart: AutomationRestart? = nil,
                note: String = "", updatedAt: TimeInterval? = nil, icon: RowIcon? = nil, folder: String? = nil) {
        self.id = id
        self.schedule = schedule
        self.kind = kind
        self.command = command
        self.prompt = prompt
        self.model = model
        self.permissionMode = permissionMode
        self.args = args
        self.dir = dir
        self.env = env
        self.secretEnv = secretEnv
        self.timeout = timeout
        self.enabled = enabled
        self.catchUp = catchUp
        self.restart = restart
        self.note = note
        self.updatedAt = updatedAt
        self.icon = icon
        self.folder = folder
    }

    private enum CodingKeys: String, CodingKey {
        case id, schedule, kind, command, prompt, model, permissionMode, args, dir, env, secretEnv, timeout, enabled, catchUp, restart, note, updatedAt, icon, folder
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id),
                  schedule: try values.decode(String.self, forKey: .schedule),
                  kind: try values.decode(Kind.self, forKey: .kind),
                  command: try values.decodeIfPresent(String.self, forKey: .command),
                  prompt: try values.decodeIfPresent(String.self, forKey: .prompt),
                  model: try values.decodeIfPresent(String.self, forKey: .model),
                  permissionMode: try values.decodeIfPresent(String.self, forKey: .permissionMode),
                  args: try values.decodeIfPresent([String].self, forKey: .args) ?? [],
                  dir: try values.decode(String.self, forKey: .dir),
                  env: try values.decodeIfPresent([String: String].self, forKey: .env) ?? [:],
                  secretEnv: try values.decodeIfPresent([String: String].self, forKey: .secretEnv) ?? [:],
                  timeout: try values.decodeIfPresent(Int.self, forKey: .timeout) ?? Self.defaultTimeout,
                  enabled: try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
                  catchUp: try values.decodeIfPresent(Bool.self, forKey: .catchUp) ?? true,
                  restart: try values.decodeIfPresent(AutomationRestart.self, forKey: .restart),
                  note: try values.decodeIfPresent(String.self, forKey: .note) ?? "",
                  updatedAt: try values.decodeIfPresent(TimeInterval.self, forKey: .updatedAt),
                  icon: try values.decodeIfPresent(RowIcon.self, forKey: .icon),
                  folder: try values.decodeIfPresent(String.self, forKey: .folder))
    }

    public var updated: Date? { updatedAt.map(Date.init(timeIntervalSince1970:)) }

    /// Checks everything that needs no file system.
    @discardableResult
    public func validated() throws -> AutomationSchedule {
        try Self.check(id: id)
        let schedule = try AutomationSchedule(schedule)
        func isGiven(_ text: String?) -> Bool { text?.contains { !$0.isWhitespace } ?? false }
        switch kind {
        case .shell:
            guard isGiven(command) else { throw AutomationError("a shell job needs a command") }
            guard prompt == nil, model == nil, permissionMode == nil, args.isEmpty else {
                throw AutomationError("a shell job takes a command only: prompt, model, permission mode and arguments are for claude and codex")
            }
        case .claude, .codex:
            guard let prompt, isGiven(prompt) else { throw AutomationError("a \(kind.rawValue) job needs a prompt") }
            guard command == nil else { throw AutomationError("a \(kind.rawValue) job takes a prompt, not a command") }
            // it would be read as an option
            guard !prompt.drop(while: \.isWhitespace).hasPrefix("-") else { throw AutomationError("the prompt must not start with '-'") }
            guard kind == .claude || permissionMode == nil else {
                throw AutomationError("the permission mode is for claude; give codex its options as arguments, for example --full-auto")
            }
        }
        if let permissionMode, permissionMode.isEmpty || permissionMode.contains(where: \.isWhitespace) {
            throw AutomationError("\"\(permissionMode)\" is not a permission mode")
        }
        guard dir.hasPrefix("/") else { throw AutomationError("the folder must be an absolute path, not \"\(dir)\"") }
        for name in Array(env.keys) + Array(secretEnv.keys) {
            let isName = name.first.map { !$0.isNumber } ?? false && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
            guard isName else { throw AutomationError("variable \"\(name)\": use letters, digits and _") }
            guard env[name] == nil || secretEnv[name] == nil else { throw AutomationError("\(name) is a plain variable and a secret; keep one") }
        }
        try secretEnv.values.forEach(AutomationSecret.check(name:))
        guard (1...Self.maxTimeout).contains(timeout) else { throw AutomationError("the time limit must be 1 to \(Self.maxTimeout) seconds (7 days)") }
        if let restart {
            guard schedule.isAlways else { throw AutomationError("restart options are for a monitor: give the schedule @always") }
            try restart.validate()
        }
        return schedule
    }

    public static func check(id: String) throws {
        let isID = (1...64).contains(id.count) && id.first != "-" && id.last != "-" && id.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        guard isID else { throw AutomationError("the name \"\(id)\": use 1 to 64 of a-z, 0-9 and '-', like \"weekly-deps-check\"") }
        guard id != ChatMention.assistant else { throw AutomationError("\(id) is the name of the assistant; give the job another one") }
    }

    /// The name of a folder of the Automations list, trimmed; nil for none.
    public static func checked(folder: String?) throws -> String? {
        guard let name = folder?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        guard name.count <= 64, !name.contains(where: { $0.isNewline || $0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }) else {
            throw AutomationError("the folder name \"\(name)\": use at most 64 characters on one line")
        }
        return name
    }

    /// Everything that decides what a run does with its secrets. The user allows a job with this; a change needs a new yes, but
    /// another schedule, time limit or note does not.
    public var secretScope: String {
        let scope = AutomationSecretScope(kind: kind, command: command, prompt: prompt, model: model, permissionMode: permissionMode,
                                          args: args, dir: dir, env: env, secretEnv: secretEnv)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(scope)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

struct AutomationSecretScope: Codable, Equatable {
    var kind: AutomationJob.Kind
    var command: String?
    var prompt: String?
    var model: String?
    var permissionMode: String?
    var args: [String]
    var dir: String
    var env: [String: String]
    var secretEnv: [String: String]
}

/// The rules for a secret. Its value lives in the login keychain and is in no job, reply, log or chat.
public enum AutomationSecret {
    public static let maxValue = 64 * 1024
    static let maxDescription = 500

    public static func check(name: String) throws {
        let isName = (1...64).contains(name.count) && !name.hasPrefix("-") && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        guard isName else { throw AutomationError("the secret name \"\(name)\": use 1 to 64 letters, digits, '.', '_' and '-', like \"github-token\"") }
    }

    public static func check(value: String) throws {
        guard !value.isEmpty else { throw AutomationError("the value is empty") }
        guard value.utf8.count <= maxValue else { throw AutomationError("the value is longer than \(maxValue) bytes") }
        guard !value.utf8.contains(0) else { throw AutomationError("the value has a NUL byte, which a variable cannot hold") }
    }

    public static func check(description: String) throws {
        guard description.count <= maxDescription else { throw AutomationError("the description is longer than \(maxDescription) characters") }
    }

    /// Shorter values stay in a log: to hide "a" would change every word.
    static let minHidden = 4

    /// Puts `<secret NAME>` in the place of each value.
    public static func hide(_ secrets: [(name: String, value: Data)], in text: Data) -> Data {
        secrets.filter { $0.value.count >= minHidden }.reduce(text) { text, secret in
            var clean = Data()
            var start = text.startIndex
            while let found = text.range(of: secret.value, in: start ..< text.endIndex) {
                clean.append(text[start ..< found.lowerBound])
                clean.append(Data("<secret \(secret.name)>".utf8))
                start = found.upperBound
            }
            clean.append(text[start...])
            return clean
        }
    }
}

/// When a monitor, a job that is always on, starts again after its run ended.
public struct AutomationRestart: Codable, Equatable, Sendable {
    public enum Condition: String, Codable, CaseIterable, Sendable { case always, failure, success }

    public static let defaultDelay = 5
    static let maxDelay = 24 * 3600
    static let maxBackoff = 300
    /// A run that stayed up this long was healthy: the count of restarts in a row begins again.
    static let stableAfter: TimeInterval = 60

    public var on: Condition
    /// The most restarts in a row; nil without a limit.
    public var max: Int?
    /// The wait before the first restart in a row, in seconds. It doubles with each further one.
    public var delay: Int
    /// Exit codes that never start it again.
    public var stopCodes: [Int32]

    public init(on: Condition = .always, max: Int? = nil, delay: Int = AutomationRestart.defaultDelay, stopCodes: [Int32] = []) {
        self.on = on
        self.max = max
        self.delay = delay
        self.stopCodes = stopCodes
    }

    private enum CodingKeys: String, CodingKey { case on, max, delay, stopCodes }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(on: try values.decodeIfPresent(Condition.self, forKey: .on) ?? .always,
                  max: try values.decodeIfPresent(Int.self, forKey: .max),
                  delay: try values.decodeIfPresent(Int.self, forKey: .delay) ?? Self.defaultDelay,
                  stopCodes: try values.decodeIfPresent([Int32].self, forKey: .stopCodes) ?? [])
    }

    func validate() throws {
        guard (1...Self.maxDelay).contains(delay) else { throw AutomationError("the restart delay must be 1 to \(Self.maxDelay) seconds (1 day)") }
        guard max.map({ $0 >= 0 }) ?? true else { throw AutomationError("the most restarts must be 0 or more") }
    }

    public enum Next: Equatable, Sendable {
        case restart(after: Int, inARow: Int)
        /// `gaveUp`: because of `max`, which the user has to know.
        case stop(why: String, gaveUp: Bool)
    }

    /// The wait before restart number `count` in a row.
    func wait(_ count: Int) -> Int {
        let top = Swift.max(Self.maxBackoff, delay)
        return count > 20 ? top : min(top, delay << Swift.max(0, count - 1))
    }

    /// `restarts` are the restarts in a row before `run` ended.
    public func next(after run: AutomationRun, restarts: Int) -> Next {
        if run.status == .canceled { return .stop(why: "its run was stopped", gaveUp: false) }
        if let code = run.exitCode, stopCodes.contains(code) { return .stop(why: "it ended with the stop code \(code)", gaveUp: false) }
        switch (on, run.hasFailed) {
        case (.failure, false): return .stop(why: "it succeeded, and it restarts after a failure only", gaveUp: false)
        case (.success, true): return .stop(why: "it failed, and it restarts after a success only", gaveUp: false)
        default: break
        }
        let before = (run.seconds() ?? 0) >= Self.stableAfter ? 0 : restarts
        if let max, before >= max { return .stop(why: "it was restarted \(Self.times(max)) in a row and ended again", gaveUp: true) }
        return .restart(after: wait(before + 1), inARow: before + 1)
    }

    public var words: String {
        let when = switch on {
        case .always: "restarted when it ends"
        case .failure: "restarted when it fails"
        case .success: "restarted when it succeeds"
        }
        guard let max else { return when }
        return max == 0 ? "never restarted" : "\(when), at most \(Self.times(max)) in a row"
    }

    private static func times(_ count: Int) -> String { count == 1 ? "1 time" : "\(count) times" }
}
