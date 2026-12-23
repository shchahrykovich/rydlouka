import Foundation

/// A file that differs from a commit.
public struct FolderChange: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case changed, added, deleted }

    public let path: String
    public let kind: Kind
    /// Lines added and removed; nil for a file that is not text and for a new file git does not track.
    public let added: Int?
    public let removed: Int?
    public var id: String { path }

    public init(path: String, kind: Kind, added: Int? = nil, removed: Int? = nil) {
        self.path = path
        self.kind = kind
        self.added = added
        self.removed = removed
    }
}

/// A worktree of the repository and what it has that the main branch has not.
public struct WorktreeWork: Identifiable, Equatable, Sendable {
    public let path: String
    /// The branch, or the start of the commit when it is on none.
    public let name: String
    public let commits: Int
    public let lastCommit: Date?
    /// The commit its files are compared with.
    public let since: String
    /// Whether the files are compared as committed: this checkout's other changes have a list of their own.
    public let isCommittedOnly: Bool
    public let changes: [FolderChange]
    public var id: String { path }
    public var isInMain: Bool { commits == 0 && changes.isEmpty }
}

public struct FolderChanges: Equatable, Sendable {
    /// The main branch, which the worktrees are compared with; nil when none was found.
    public let main: String?
    public let uncommitted: [FolderChange]
    public let worktrees: [WorktreeWork]
}

#if !os(iOS)
/// Reads what git knows about a folder. It never writes: no index refresh, so it cannot hold a lock an agent needs. A
/// downloaded repository can name programs for git to run; none of them runs here (`neutral`).
public enum FolderGit {
    struct Tree: Equatable {
        var path: String
        var head = ""
        var branch: String?
        var isMissing = false
    }

    /// The main branch by its short name, and by its full one for git: a short name can look like an option.
    private struct Main {
        let name: String
        let ref: String
    }

    // `/usr/bin/git` is left out: without Apple's tools it opens an install window
    static let programs = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
                           "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
    private static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// nil when the folder is in no repository, or this Mac has no git.
    public static func read(_ folder: String) -> FolderChanges? {
        guard let top = line(["rev-parse", "--show-toplevel"], in: folder) else { return nil }
        let head = line(["rev-parse", "--verify", "--quiet", "HEAD"], in: folder) ?? emptyTree
        // git names files by their real path, and the folder can be reached through a link
        let real = realpath(folder, nil).map { path in defer { free(path) }; return String(cString: path) } ?? folder
        let uncommitted = changes(in: folder, top: top, since: head, committedOnly: false).map { change in
            guard FolderRows.holds(real, change.path) else { return change }
            return FolderChange(path: folder + change.path.dropFirst(real.count), kind: change.kind, added: change.added, removed: change.removed)
        }
        let mains = mainBranches(in: folder)
        guard !mains.isEmpty else { return FolderChanges(main: nil, uncommitted: uncommitted, worktrees: []) }
        let trees = output(["worktree", "list", "--porcelain", "-z"], in: folder).map(worktrees) ?? []
        let work = trees.compactMap { tree -> WorktreeWork? in
            guard !tree.isMissing, !Task.isCancelled else { return nil }
            let isThis = tree.path == top
            if isThis, tree.branch == mains[0].name { return nil }
            let found = self.work(of: tree, mains: mains, isThis: isThis)
            return found?.isInMain == true && (isThis || tree.branch == mains[0].name) ? nil : found
        }
        return FolderChanges(main: mains[0].name, uncommitted: uncommitted,
                             worktrees: work.sorted { ($0.lastCommit ?? .distantPast) > ($1.lastCommit ?? .distantPast) })
    }

    /// The change as a patch; empty when there is nothing to show as text.
    public static func patch(of change: FolderChange, in tree: String, since commit: String?, committedOnly: Bool = false) -> String {
        let commit = commit ?? line(["rev-parse", "--verify", "--quiet", "HEAD"], in: tree) ?? emptyTree
        let range = committedOnly ? [commit, "HEAD"] : [commit]
        let path = FolderRows.holds(tree, change.path) ? "./" + change.path.dropFirst(tree.count + 1) : change.path
        var patch = output(["diff"] + diffOptions + range + ["--", path], in: tree) ?? Data()
        if patch.isEmpty, change.kind == .added {
            patch = output(["diff"] + diffOptions + ["--no-index", "--", "/dev/null", path], in: tree, accepting: [0, 1]) ?? Data()
        }
        return named(patch, old: (change.path as NSString).lastPathComponent, new: (change.path as NSString).lastPathComponent)
    }

    /// The hunks alone under plain names, which say what language the lines are in.
    private static func named(_ patch: Data, old: String, new: String) -> String {
        let rows = String(decoding: patch, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).drop { !$0.hasPrefix("@@") }
        return rows.isEmpty ? "" : (["--- \(old)", "+++ \(new)"] + rows.map(String.init)).joined(separator: "\n")
    }

    /// What git leaves out below the folder, a whole folder as one path.
    public static func ignored(in folder: String) -> Set<String> {
        let found = output(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"], in: folder) ?? Data()
        return Set(fields(found).map { folder + "/" + ($0.hasSuffix("/") ? String($0.dropLast()) : $0) })
    }

    /// `text` against the file on disk, as a patch.
    public static func patch(from file: String, to text: String) -> String {
        let mine = FileManager.default.temporaryDirectory.appendingPathComponent("folder-edit-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: mine.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return "" }
        defer { try? FileManager.default.removeItem(at: mine) }
        let old = FileManager.default.fileExists(atPath: file) ? file : "/dev/null"
        let patch = output(["diff"] + diffOptions + ["--no-index", "--", old, mine.path], in: "/", accepting: [0, 1]) ?? Data()
        return named(patch, old: (file as NSString).lastPathComponent, new: (file as NSString).lastPathComponent)
    }

    // any other submodule format starts a git inside the submodule, which follows that repository's settings
    private static let diffOptions = ["--no-color", "--no-ext-diff", "--no-textconv", "--no-renames", "--ignore-submodules=dirty",
                                      "--submodule=short"]

    private static func mainBranches(in folder: String) -> [Main] {
        let remote = line(["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"], in: folder).flatMap { ref in
            ref.hasPrefix("refs/remotes/origin/") ? Main(name: String(ref.dropFirst("refs/remotes/origin/".count)), ref: ref) : nil
        }
        let local = (remote.map { [$0.name] } ?? ["main", "master"]).map { Main(name: $0, ref: "refs/heads/" + $0) }
        let exists = { (main: Main) in line(["rev-parse", "--verify", "--quiet", main.ref + "^{commit}"], in: folder) != nil }
        return [local.first(where: exists), remote.flatMap { exists($0) ? $0 : nil }].compactMap { $0 }
    }

    private static func work(of tree: Tree, mains: [Main], isThis: Bool) -> WorktreeWork? {
        let name = tree.branch ?? String(tree.head.prefix(8))
        guard let count = line(["rev-list", "--count", "HEAD", "--not"] + mains.map(\.ref), in: tree.path).flatMap({ Int($0) }) else { return nil }
        // of the local and the remote main branch, the one that has more of this work
        let nearest = mains.map(\.ref).map { main in (main, line(["rev-list", "--count", "\(main)..HEAD"], in: tree.path).flatMap { Int($0) } ?? .max) }
            .min { $0.1 < $1.1 }?.0 ?? mains[0].ref
        guard let since = line(["merge-base", "HEAD", nearest], in: tree.path) else { return nil }
        let seconds = line(["log", "-1", "--no-show-signature", "--format=%ct"], in: tree.path).flatMap { TimeInterval($0) }
        return WorktreeWork(path: tree.path, name: name, commits: count, lastCommit: seconds.map { Date(timeIntervalSince1970: $0) }, since: since,
                            isCommittedOnly: isThis, changes: changes(in: tree.path, top: tree.path, since: since, committedOnly: isThis))
    }

    private static func changes(in folder: String, top: String, since commit: String, committedOnly: Bool) -> [FolderChange] {
        let range = committedOnly ? [commit, "HEAD"] : [commit]
        var found = output(["diff", "--raw", "--numstat", "-z"] + diffOptions + range + ["--", "."], in: folder).map { changes($0, top: top) } ?? []
        if !committedOnly, let new = output(["ls-files", "--others", "--exclude-standard", "--full-name", "-z"], in: folder) {
            found += fields(new).map { FolderChange(path: top + "/" + $0, kind: .added) }
        }
        return found.sorted { $0.path.compare($1.path, options: [.caseInsensitive, .numeric]) == .orderedAscending }
    }

    /// Reads `git diff --raw --numstat -z`: first a pair for each file, `:… M` and its path, then `added TAB removed TAB path`.
    static func changes(_ data: Data, top: String) -> [FolderChange] {
        var kinds: [(path: String, kind: FolderChange.Kind)] = []
        var lines: [String: (Int?, Int?)] = [:]
        var fields = Self.fields(data)[...]
        while let field = fields.popFirst() {
            if field.hasPrefix(":") {
                guard let path = fields.popFirst() else { break }
                let kind: FolderChange.Kind = field.last == "A" ? .added : field.last == "D" ? .deleted : .changed
                kinds.append((path, kind))
            } else {
                let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                if parts.count == 3 { lines[String(parts[2])] = (Int(parts[0]), Int(parts[1])) }
            }
        }
        return kinds.map { FolderChange(path: top + "/" + $0.path, kind: $0.kind, added: lines[$0.path]?.0, removed: lines[$0.path]?.1) }
    }

    static func worktrees(_ data: Data) -> [Tree] {
        var trees: [Tree] = []
        for field in fields(data, keepsEmpty: true) {
            let parts = field.split(separator: " ", maxSplits: 1).map(String.init)
            guard let key = parts.first else { continue }
            let value = parts.count > 1 ? parts[1] : ""
            if key == "worktree" { trees.append(Tree(path: value)); continue }
            guard !trees.isEmpty else { continue }
            let last = trees.count - 1
            switch key {
            case "HEAD": trees[last].head = value
            case "branch": trees[last].branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst("refs/heads/".count)) : value
            case "bare", "prunable": trees[last].isMissing = true
            default: break
            }
        }
        return trees
    }

    private static func fields(_ data: Data, keepsEmpty: Bool = false) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: !keepsEmpty).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func line(_ arguments: [String], in folder: String) -> String? {
        output(arguments, in: folder).flatMap { String(decoding: $0, as: UTF8.self).trimmedOrNil }
    }

    /// Settings that empty the filters the repository's own configuration names. Those of the user's configuration, such as Git LFS, stay.
    /// nil when a name is not plain ASCII: it could not be given back to git byte for byte, and its filter would run.
    private static func neutral(in folder: String) -> [String: String]? {
        let query = ["--includes", "--null", "--name-only", "--get-regexp", "^filter\\..*\\.(clean|smudge|process|required)$"]
        let names = ["--local", "--worktree"].flatMap { (output(["config", $0] + query, in: folder) ?? Data()).split(separator: 0) }
        guard names.allSatisfy({ $0.allSatisfy { $0 < 0x80 } }) else { return nil }
        let keys = Set(names.map { String(decoding: $0, as: UTF8.self) })
        var settings = ["GIT_CONFIG_COUNT": "\(keys.count)"]
        for (index, key) in keys.enumerated() {
            settings["GIT_CONFIG_KEY_\(index)"] = key
            settings["GIT_CONFIG_VALUE_\(index)"] = key.hasSuffix(".required") ? "false" : ""
        }
        return settings
    }

    private static func output(_ arguments: [String], in folder: String, accepting codes: Set<Int32> = [0], limit: TimeInterval = 30) -> Data? {
        guard let program = programs.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = ["-c", "core.fsmonitor=false", "-c", "core.quotepath=off"] + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        // a partial clone fetches what it lacks, by a command the repository can name
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_LITERAL_PATHSPECS": "1",
                      "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none", "LC_ALL": "C"]) { $1 }
        // reading files is what runs filters
        if arguments.first == "diff" {
            guard let settings = neutral(in: folder) else { return nil }
            process.environment?.merge(settings) { $1 }
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let pid = process.processIdentifier
        let stop = DispatchWorkItem { kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: stop)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        stop.cancel()
        return process.terminationReason == .exit && codes.contains(process.terminationStatus) ? data : nil
    }
}
#endif
