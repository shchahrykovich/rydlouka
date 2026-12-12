import Foundation

/// A call Claude Code refused in a chat answer, which has no one to ask; the user can allow it once in the chat.
public struct ChatDenial: Equatable, Sendable {
    /// What the user reads: the command, or what the tool was to do.
    public let shown: String
    /// The `--allowedTools` rule, which lasts for one answer.
    public let rule: String
    /// What the rule allows beyond this call, which the user has to read before allowing it; nil when it allows this call alone.
    public let wider: String?
    /// The folders a command names outside the working folder: Claude Code refuses such a path even to a command that is allowed.
    public let folders: [String]

    public init(shown: String, rule: String, wider: String? = nil, folders: [String] = []) {
        self.shown = shown
        self.rule = rule
        self.wider = wider
        self.folders = folders
    }

    init?(tool: String, input: [String: Any]) {
        switch tool {
        case "Bash":
            guard let command = input["command"] as? String, !command.isEmpty else { return nil }
            folders = Self.folders(in: command)
            // `*` in a Bash rule matches any text, and the rule syntax has no escape for it
            let more = [command.contains("*") ? "any command like it, with any text at each *" : nil,
                        folders.isEmpty ? nil : "files in " + folders.joined(separator: ", ")].compactMap(\.self)
            (shown, rule, wider) = (command, "Bash(\(command))", more.isEmpty ? nil : more.joined(separator: " and "))
        case "Edit", "Write", "MultiEdit", "NotebookEdit":
            guard let given = input["file_path"] as? String ?? input["notebook_path"] as? String, given.hasPrefix("/") else { return nil }
            let path = URL(fileURLWithPath: given).standardizedFileURL.path
            // a rule's `//` starts a path at the root; a single `/` is the folder of the settings file
            // the rule is a gitignore pattern, so these characters match other files too
            let pattern = path.contains { "*?[]{}\\!".contains($0) }
            (shown, rule, wider, folders) = ("\(tool) \(path)", "Edit(/\(path))", pattern ? "any file like \(path)" : nil, [])
        case "WebFetch":
            guard let url = input["url"] as? String, let host = URL(string: url)?.host(), !host.isEmpty else { return nil }
            (shown, rule, wider, folders) = ("Fetch \(url)", "WebFetch(domain:\(host))", "any page of \(host)", [])
        default:
            // a rule cannot narrow another tool to its input
            let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])
            let details = data.flatMap { String(data: $0, encoding: .utf8) }.map { $0 == "{}" ? "" : " " + $0 } ?? ""
            (shown, rule, wider, folders) = (tool + details, tool, "\(tool) with any input", [])
        }
    }

    /// The folder of each absolute path in `command`, or the path itself when it is a folder; never the root.
    static func folders(in command: String) -> [String] {
        var seen = Set<String>()
        return words(of: command).compactMap { word -> String? in
            let path = word.hasPrefix("~/") ? NSHomeDirectory() + word.dropFirst() : word
            guard path.hasPrefix("/") else { return nil }
            var isFolder: ObjCBool = false
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let folder = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue ? url : url.deletingLastPathComponent()
            return folder.path == "/" ? nil : folder.path
        }
        .filter { seen.insert($0).inserted }
    }

    /// The words of a shell command, with its quotes taken off.
    private static func words(of command: String) -> [String] {
        var words: [String] = [], word = "", quote: Character?, escaped = false, started = false
        for character in command {
            if escaped {
                (word, escaped) = (word + String(character), false)
            } else if character == "\\", quote != "'" {
                (escaped, started) = (true, true)
            } else if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "'" || character == "\"" {
                (quote, started) = (character, true)
            } else if character.isWhitespace {
                if started { words.append(word) }
                (word, started) = ("", false)
            } else {
                (word, started) = (word + String(character), true)
            }
        }
        return started ? words + [word] : words
    }

    /// The calls a `result` line of `--output-format stream-json` says were refused, each once.
    static func denials(in line: String) -> [ChatDenial] {
        guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let refused = event["permission_denials"] as? [[String: Any]] else { return [] }
        var rules = Set<String>()
        return refused.compactMap { call in
            (call["tool_name"] as? String).flatMap { ChatDenial(tool: $0, input: call["tool_input"] as? [String: Any] ?? [:]) }
        }
        .filter { rules.insert($0.rule).inserted }
    }
}
