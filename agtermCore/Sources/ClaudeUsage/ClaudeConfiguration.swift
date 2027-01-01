import Foundation

/// One Claude Code setup: its folder (`CLAUDE_CONFIG_DIR`) holds its settings, login and past sessions.
public struct ClaudeConfiguration: Codable, Equatable, Sendable, Identifiable {
    public static let defaultID = "default"

    public var id: String
    public var name: String
    /// As the user wrote it; may start with `~`.
    public var folder: String
    /// The program to run; `claude` is looked up by the login shell.
    public var command: String
    /// Added to every new session, as in a shell.
    public var arguments: String
    public var showsLimits: Bool
    public var countsSessions: Bool

    public init(id: String, name: String, folder: String, command: String = "claude", arguments: String = "", showsLimits: Bool = true,
                countsSessions: Bool = true) {
        self.id = id
        self.name = name
        self.folder = folder
        self.command = command
        self.arguments = arguments
        self.showsLimits = showsLimits
        self.countsSessions = countsSessions
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = try fields.decode(String.self, forKey: .name)
        folder = try fields.decode(String.self, forKey: .folder)
        command = try fields.decodeIfPresent(String.self, forKey: .command) ?? "claude"
        arguments = try fields.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        showsLimits = try fields.decodeIfPresent(Bool.self, forKey: .showsLimits) ?? true
        countsSessions = try fields.decodeIfPresent(Bool.self, forKey: .countsSessions) ?? true
    }

    public static let standard = ClaudeConfiguration(id: defaultID, name: "Default", folder: "~/.claude")

    public var isDefault: Bool { id == Self.defaultID }

    /// The folder as an absolute path.
    public var path: String { Self.expand(folder) }

    public static func expand(_ folder: String) -> String {
        let folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard folder == "~" || folder.hasPrefix("~/") else { return folder }
        return FileManager.default.homeDirectoryForCurrentUser.path + folder.dropFirst()
    }

    public var projects: URL { URL(fileURLWithPath: path).appendingPathComponent("projects") }

    /// The shell command that runs Claude Code with this configuration. The default one unsets the variable instead
    /// of naming its folder: with the variable set, Claude Code looks for its login in another place.
    public func shellCommand(_ arguments: String, withoutAPIKey: Bool = false) -> String {
        var words = ["env"]
        if withoutAPIKey { words += ["-u", "ANTHROPIC_API_KEY"] }
        words += isDefault ? ["-u", "CLAUDE_CONFIG_DIR"] : ["CLAUDE_CONFIG_DIR=" + Self.quoted(path)]
        let program = Self.expand(command)
        words.append(program.isEmpty ? "claude" : Self.quoted(program))
        let arguments = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        return (arguments.isEmpty ? words : words + [arguments]).joined(separator: " ")
    }

    /// The command of a new session in a terminal, which can also work in `directories`.
    public func launchCommand(adding directories: [String] = []) -> String { shellCommand(arguments + Self.added(directories)) }

    /// The command that opens a past session again.
    public func resumeCommand(_ session: String, adding directories: [String] = []) -> String {
        shellCommand("--resume " + Self.quoted(session) + " " + arguments + Self.added(directories))
    }

    /// `--add-dir` takes every word up to the next option, so each directory has its own and they come last.
    private static func added(_ directories: [String]) -> String { directories.map { " --add-dir " + quoted($0) }.joined() }

    /// `command` run by the user's interactive login shell, where the PATH is the one they know. Claude Code takes
    /// the place of the shell. zsh starts without job control: the pane then has no captured program, so a restart
    /// runs this whole command again and Claude Code keeps its folder.
    /// With `statusFolder`, the status of `command` is saved there under the session's id (`ClaudeExitStatus`).
    public static func terminalCommand(_ command: String, in folder: String, shell: String, statusFolder: String? = nil) -> String {
        let isZsh = shell.hasSuffix("/zsh")
        let program = statusFolder.map { inFolder(folder, command, statusFolder: $0) } ?? inFolder(folder, command)
        return ([quoted(shell)] + (isZsh ? ["+m"] : []) + ["-lic", quoted("exec " + program)]).joined(separator: " ")
    }

    private static func inFolder(_ folder: String, _ command: String, statusFolder: String) -> String {
        "/bin/sh -c " + quoted("cd " + quoted(folder) + " && " + command + "; s=$?; echo \"$s\" > " + quoted(statusFolder)
            + "/\"$AGTERM_SESSION_ID\"; exit \"$s\"")
    }

    /// A start file of the user's shell can end with `cd`, so the folder is set after it. `/bin/sh` does that, because
    /// `cd` is often an alias in an interactive shell.
    static func inFolder(_ folder: String, _ command: String) -> String {
        "/bin/sh -c " + quoted("cd " + quoted(folder) + " && exec " + command)
    }

    /// The status of a shell that did not find the program.
    static let commandNotFound: Int32 = 127
    private static let installPlaces = ["~/.local/bin/claude", "~/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]

    /// An app started from Finder has no PATH from the user's shell, so the login shell runs the command, then the
    /// interactive one, then the places where Claude Code installs itself.
    func loginShellAttempts(_ arguments: String, in folder: String? = nil) -> [[String]] {
        func both(_ configuration: ClaudeConfiguration) -> [[String]] {
            let program = configuration.shellCommand(arguments, withoutAPIKey: true)
            let command = folder.map { Self.inFolder($0, program) } ?? program
            return [["-l", "-c", command], ["-l", "-i", "-c", command]]
        }
        guard !command.contains("/") else { return both(self) }
        return both(self) + Self.installPlaces.filter { FileManager.default.isExecutableFile(atPath: Self.expand($0)) }.flatMap { place in
            var installed = self
            installed.command = place
            return both(installed)
        }
    }

    static func quoted(_ word: String) -> String {
        let plain = !word.isEmpty && word.utf8.allSatisfy { byte in
            (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || (0x61 ... 0x7A).contains(byte) || "/._-+@%".utf8.contains(byte)
        }
        return plain ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The account of the folder's login; nil when nobody logged in.
    public var account: String? {
        struct File: Decodable {
            struct Account: Decodable { var emailAddress: String? }
            var oauthAccount: Account?
        }
        let path = isDefault ? FileManager.default.homeDirectoryForCurrentUser.path + "/.claude.json" : path + "/.claude.json"
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONDecoder().decode(File.self, from: data))?.oauthAccount?.emailAddress
    }
}

/// Every configuration, in `claude.json` of the state folder.
public struct ClaudeConfigurations: Codable, Equatable, Sendable {
    /// The default one is always first.
    public private(set) var all: [ClaudeConfiguration]
    /// The configuration of a new Claude session.
    public var newSession: String

    public init() {
        all = [.standard]
        newSession = ClaudeConfiguration.defaultID
    }

    public enum Failure: LocalizedError, Equatable {
        case noName, nameTaken(String), noFolder, folderTaken(String), folderExists(String), folderMissing(String), defaultStays, unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .noName: return "Give the configuration a name."
            case let .nameTaken(name): return "There is already a configuration named “\(name)”."
            case .noFolder: return "Choose a folder."
            case let .folderTaken(name): return "“\(name)” already uses this folder."
            case let .folderExists(path): return "The folder \(path) already exists. Choose “Use an existing folder”."
            case let .folderMissing(path): return "There is no folder \(path)."
            case .defaultStays: return "The Default configuration cannot be removed."
            case let .unreadable(path): return "Cannot read \(path)."
            }
        }
    }

    public subscript(id: String) -> ClaudeConfiguration? { all.first { $0.id == id } }

    public var forNewSession: ClaudeConfiguration { self[newSession] ?? all[0] }

    private func check(name: String, folder: String, except id: String? = nil) throws {
        let others = all.filter { $0.id != id }
        guard !name.isEmpty else { throw Failure.noName }
        if let same = others.first(where: { $0.name.lowercased() == name.lowercased() }) { throw Failure.nameTaken(same.name) }
        let path = ClaudeConfiguration.expand(folder)
        guard path.hasPrefix("/"), path != "/" else { throw Failure.noFolder }
        func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
        if let same = others.first(where: { real($0.path) == real(path) }) { throw Failure.folderTaken(same.name) }
    }

    /// Adds a configuration for a folder that is there.
    @discardableResult
    public mutating func add(name: String, folder: String) throws -> ClaudeConfiguration {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try check(name: name, folder: folder)
        let path = ClaudeConfiguration.expand(folder)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { throw Failure.folderMissing(path) }
        let slug = Self.slug(name)
        var id = slug
        var number = 2
        while self[id] != nil {
            id = "\(slug)-\(number)"
            number += 1
        }
        let added = ClaudeConfiguration(id: id, name: name, folder: folder)
        all.append(added)
        return added
    }

    /// Makes a new folder with copies of `items` from the default folder, and adds it. The login and the past
    /// sessions are not among the items, so they are never copied.
    @discardableResult
    public mutating func create(name: String, folder: String, copying items: Set<CopiedItem>) throws -> ClaudeConfiguration {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try check(name: name, folder: folder)
        let manager = FileManager.default
        let path = ClaudeConfiguration.expand(folder)
        guard !manager.fileExists(atPath: path) else { throw Failure.folderExists(path) }
        try manager.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            for file in items.flatMap(\.files) where manager.fileExists(atPath: all[0].path + "/" + file) {
                try manager.copyItem(atPath: all[0].path + "/" + file, toPath: path + "/" + file)
            }
            return try add(name: name, folder: folder)
        } catch {
            // the folder was not there before, so everything in it is ours
            try? manager.removeItem(atPath: path)
            throw error
        }
    }

    public enum CopiedItem: String, CaseIterable, Sendable {
        case settings, instructions, skills

        var files: [String] {
            switch self {
            case .settings: return ["settings.json"]
            case .instructions: return ["CLAUDE.md"]
            case .skills: return ["skills", "agents", "commands"]
            }
        }
    }

    public mutating func update(_ configuration: ClaudeConfiguration) throws {
        guard let i = all.firstIndex(where: { $0.id == configuration.id }) else { return }
        try check(name: configuration.name.trimmingCharacters(in: .whitespacesAndNewlines), folder: configuration.folder, except: configuration.id)
        all[i] = configuration
    }

    /// Takes a configuration off the list. Its folder stays on disk.
    public mutating func remove(_ id: String) throws {
        guard id != ClaudeConfiguration.defaultID else { throw Failure.defaultStays }
        all.removeAll { $0.id == id }
        if newSession == id { newSession = ClaudeConfiguration.defaultID }
    }

    public static func suggestedFolder(for name: String) -> String { "~/.claude-" + slug(name) }

    static func slug(_ name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false) ?? name
        let plain = latin.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")).lowercased()
        let words = plain.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
        return words.isEmpty ? "configuration" : words.joined(separator: "-")
    }

    static func file(in state: URL) -> URL { state.appendingPathComponent("claude.json") }

    /// The saved list; only the default configuration when nothing was saved.
    public static func load(from state: URL) throws -> ClaudeConfigurations {
        let file = file(in: state)
        guard FileManager.default.fileExists(atPath: file.path) else { return ClaudeConfigurations() }
        guard let data = try? Data(contentsOf: file), var saved = try? JSONDecoder().decode(ClaudeConfigurations.self, from: data) else {
            throw Failure.unreadable(file.path)
        }
        if saved[ClaudeConfiguration.defaultID] == nil { saved.all.insert(.standard, at: 0) }
        return saved
    }

    public func save(to state: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try encoder.encode(self).write(to: Self.file(in: state), options: .atomic)
    }
}
