import Foundation

/// FolderCommit is one commit in the history a Files page shows.
public struct FolderCommit: Codable, Equatable, Identifiable, Sendable {
    /// Ref is a name that points at the commit.
    public struct Ref: Codable, Equatable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case branch, remote, tag }

        public let kind: Kind
        public let name: String
        /// isHead is the branch checked out in the folder shown.
        public let isHead: Bool
    }

    public let id: String
    public let parents: [String]
    public let refs: [Ref]
    public let author: String
    /// date is when it was committed, which orders the list.
    public let date: Date
    public let title: String
    /// file is what it changed in the file whose history is shown, nil in the history of the folder.
    public var file: FolderChange.File?

    public var short: String { String(id.prefix(8)) }

    func matches(_ words: String) -> Bool {
        id.hasPrefix(words.lowercased()) || ([title, author] + refs.map(\.name)).contains { $0.localizedCaseInsensitiveContains(words) }
    }
}

/// FolderHistory is the commits that changed the folder a Files page shows, newest first.
public struct FolderHistory: Codable, Equatable, Sendable {
    /// Scope is which commits are asked for.
    public struct Scope: Codable, Equatable, Sendable {
        /// page is how many commits are read at first and added each time the end of the list is reached.
        public static let page = 300

        /// ref is a branch's full name, nil for the commit checked out.
        public var ref: String?
        /// all takes in every branch, in place of `ref`.
        public var all = false
        /// file is the one whose history is shown, followed through its renames.
        public var file: String?
        public var filter = ""
        public var limit = Scope.page

        public init(ref: String? = nil, file: String? = nil) { (self.ref, self.file) = (ref, file) }
    }

    public let commits: [FolderCommit]
    /// hasMore is true when older commits were left out.
    public let hasMore: Bool
    /// changed counts the files with changes that are not committed.
    public let changed: Int
    /// branches are full names, the folder's own ones before the remotes'.
    public let branches: [String]
    /// github is nil for a repository that is not there, and from an owner too old to tell.
    public var github: GitHub?

    public struct GitHub: Codable, Equatable, Sendable {
        public let repository: GitHubRepository
        /// unpushed are the commits no remote has, which have no page yet.
        let unpushed: Set<String>

        /// page is where GitHub shows `commit`, nil for one that was not pushed.
        public func page(of commit: String) -> URL? { unpushed.contains(commit) ? nil : repository.url(commit: commit) }
    }

    /// branchName is a full name as it is shown.
    public static func branchName(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/"] where ref.hasPrefix(prefix) { return String(ref.dropFirst(prefix.count)) }
        return ref
    }
}

/// FolderHistoryView is how the history shows a commit's files: one beside their list, or all one under another.
public enum FolderHistoryView: String, Codable, Sendable {
    case one, all
}

/// FolderHistoryTarget is where a command leads the history: a commit by its hash or as `FolderState.uncommitted`, the
/// file it is limited to, and how the commit's files show.
public struct FolderHistoryTarget: Equatable, Sendable {
    public let commit: String?
    public let file: String?
    public let view: FolderHistoryView?

    public init(commit: String? = nil, file: String? = nil, view: FolderHistoryView? = nil) {
        (self.commit, self.file, self.view) = (commit, file, view)
    }

    public var isAimed: Bool { commit != nil || file != nil || view != nil }
}

/// FolderChange is one commit, or what is not committed yet, with the files it changed in the folder shown.
public struct FolderChange: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Identifiable, Sendable {
        public let path: String
        public let mark: FileTreeListing.Mark
        /// from is a renamed file's old path.
        public var from: String?
        /// added and removed count lines, nil for a file that has none to count.
        public var added: Int?
        public var removed: Int?
        /// stamp is the version of a file that is not committed, so a page sees it change.
        public var stamp: BoundedFile.FileStamp?

        public var id: String { path }
    }

    /// commit is nil for the changes that are not committed.
    public let commit: FolderCommit?
    /// body is the message below its title.
    public let body: String
    public let files: [File]

    /// total sums a count over the files; another machine's counts may be any number, so it stops at the largest one.
    public func total(_ count: KeyPath<File, Int?>) -> Int {
        files.reduce(0) { sum, file in
            let (next, overflows) = sum.addingReportingOverflow(max(0, file[keyPath: count] ?? 0))
            return overflows ? .max : next
        }
    }
}

/// FolderGraph draws the lines between commits, one row for each.
public enum FolderGraph {
    public struct Row: Equatable, Sendable {
        /// lane is the commit's own column.
        public let lane: Int
        /// above are the columns whose lines end at the commit, below those that start there.
        public let above: [Int]
        public let below: [Int]
        /// past are the columns whose lines pass the commit by.
        public let past: [Int]

        /// next are the columns with a line below the row.
        public var next: [Int] { Set(below + past).sorted() }
    }

    public static func rows(_ commits: [FolderCommit]) -> [Row] {
        var lanes: [String?] = [], seen: Set<String> = []
        func free() -> Int {
            if let lane = lanes.firstIndex(of: nil) { return lane }
            lanes.append(nil)
            return lanes.count - 1
        }
        return commits.map { commit in
            let above = lanes.indices.filter { lanes[$0] == commit.id }, lane = above.first ?? free()
            for index in above { lanes[index] = nil }
            let past = lanes.indices.filter { lanes[$0] != nil }
            seen.insert(commit.id)
            var below: [Int] = []
            // clocks that disagree can put a parent first, and nothing would end its line
            for (index, parent) in commit.parents.enumerated() where !seen.contains(parent) {
                let to = lanes.firstIndex(of: parent) ?? (index == 0 ? lane : free())
                lanes[to] = parent
                below.append(to)
            }
            while let last = lanes.last, last == nil { lanes.removeLast() }
            return Row(lane: lane, above: above, below: below, past: past)
        }
    }
}

#if !os(iOS)
extension FileTreeReader {
    /// maxSearched bounds the commits a filter looks through.
    private static let maxSearched = 20_000
    private static let maxCounted = 200

    /// history reads the commits of `place`, whose folder alone they and their files are limited to.
    func history(_ place: Place, _ scope: FolderHistory.Scope) -> Result<FolderHistory, Failure> {
        guard let listed = git(["for-each-ref", "--format=%(refname)%00%(symref)", "refs/heads", "refs/remotes"]), listed.status == 0 else {
            return .failure(Failure(message: "git did not list the branches"))
        }
        let branches = Self.text(listed.stdout).split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: "\0", omittingEmptySubsequences: false)
            return parts.count == 2 && parts[1].isEmpty ? String(parts[0]) : nil
        }
        let words = scope.filter.trimmingCharacters(in: .whitespaces), limit = max(1, scope.limit)
        let working = working()?.filter { scope.file == nil || $0.path == scope.file } ?? []
        func answer(_ commits: [FolderCommit]) -> Result<FolderHistory, Failure> {
            .success(FolderHistory(commits: Array(commits.prefix(limit)), hasMore: commits.count > limit, changed: working.count, branches: branches, github: github(branches)))
        }
        var starts: [String] = []
        if scope.all {
            starts = ["--branches", "--remotes"]
        } else if let ref = scope.ref {
            guard branches.contains(ref) else { return .failure(Failure(message: "no branch \(FolderHistory.branchName(ref)) any more")) }
            starts = [ref]
        }
        if !scope.all || !branches.isEmpty, scope.ref == nil {
            guard let head = git(["rev-parse", "--verify", "--quiet", "HEAD"]) else { return .failure(Failure(message: "git did not answer in time")) }
            if head.status == 0 { starts.append("HEAD") }
        }
        guard !starts.isEmpty else { return answer([]) }
        var arguments = ["--literal-pathspecs"] + Self.log + ["-n", String(words.isEmpty ? limit + 1 : Self.maxSearched)]
        if scope.file != nil { arguments += ["--follow", "--relative", "-M", "--raw", "--numstat", "--no-abbrev"] } else if !place.prefix.isEmpty { arguments.append("--parents") }
        arguments += starts + ["--"]
        if let file = scope.file { arguments.append(file) } else if !place.prefix.isEmpty { arguments.append(".") }
        guard let found = git(arguments) else { return .failure(Failure(message: "git did not read the history in time")) }
        guard found.status == 0 else { return .failure(Self.failure(found)) }
        let commits = Self.commits(found.stdout)
        return answer(words.isEmpty ? commits : commits.filter { $0.matches(words) })
    }

    /// change is the commit `id`, or what is not committed with nil.
    func change(_ id: String?) -> Result<FolderChange, Failure> {
        guard let id else {
            guard let files = working() else { return .failure(Failure(message: "git could not compare the folder")) }
            return .success(FolderChange(commit: nil, body: "", files: files))
        }
        let missing = Failure(message: "no commit \(id.prefix(12)) here")
        guard Self.isHash(id), let read = git(Self.log.dropLast() + [Self.log[Self.log.count - 1] + "%x00%b", "-n", "1", id, "--"]), read.status == 0,
              var commit = Self.commits(read.stdout).first, let files = files([parent(of: commit.id), commit.id]) else { return .failure(missing) }
        // a message that starts with a colon reads as the record of a file
        commit.file = nil
        let body = Self.fields(read.stdout, empty: true).dropFirst(6).first ?? ""
        return .success(FolderChange(commit: commit, body: body.trimmingCharacters(in: .whitespacesAndNewlines), files: files))
    }

    /// changes are the lines `id`, or what is not committed with nil, changed in the file at `path`.
    func changes(in id: String?, of path: String) -> FileChanges {
        let failed = FileChanges(note: "git could not compare it")
        guard let id else {
            guard let file = working()?.first(where: { $0.path == path }) else { return failed }
            return changes(of: .init(path: path, mark: file.mark, from: file.from), since: .init(commit: headCommit(), main: nil))
        }
        guard Self.isHash(id) else { return failed }
        let old = parent(of: id)
        guard let file = files([old, id])?.first(where: { $0.path == path }) else { return failed }
        for (commit, path) in [(old, file.from ?? path), (id, path)] where commit == old ? file.mark != .added : file.mark != .deleted {
            let size = git(["cat-file", "-s", "\(commit):./\(path)"]).flatMap { Int(Self.text($0.stdout).trimmingCharacters(in: .newlines)) }
            if size ?? 0 > TextPage.maxBytes { return FileChanges(note: "too large to compare") }
        }
        return patch(["--relative", "-M", old, id, "--"] + [file.from, path].compactMap { $0 }) ?? failed
    }

    /// changes(ofAll:) reads the files at `paths` with one `git diff`, those that fit in `FolderStack.maxBytes`. A file it leaves
    /// out is one `changes(in:of:)` has more to say about.
    func changes(in id: String?, ofAll paths: Set<String>) -> [String: FileChanges] {
        guard id.map(Self.isHash) ?? true, let old = id.map(parent) ?? headCommit(), let all = id == nil ? working() : files([old, id].compactMap { $0 }) else { return [:] }
        let wanted = all.filter { paths.contains($0.path) && $0.mark != .conflict }, tracked = wanted.filter { $0.mark != .untracked }
        let before = sizes(of: tracked.filter { $0.mark != .added }.map { $0.from ?? $0.path }, in: old)
        let after = id.map { sizes(of: tracked.filter { $0.mark != .deleted }.map(\.path), in: $0) }
        var left = FolderStack.maxBytes, found: [String: FileChanges] = [:], taken: [FolderChange.File] = []
        for file in wanted {
            let was = file.mark == .added || file.mark == .untracked ? 0 : before[file.from ?? file.path]
            let size = file.mark == .deleted ? 0 : after.map { $0[file.path] } ?? Self.size(root + "/" + file.path)
            guard let was, let size, max(was, size) <= left else { continue }
            left -= max(was, size)
            if file.mark == .untracked { found[file.path] = changes(of: .init(path: file.path, mark: .untracked), since: .init(commit: old, main: nil)) } else { taken.append(file) }
        }
        guard !taken.isEmpty, let text = patchText(["--relative", "-M", old] + [id].compactMap { $0 } + ["--"] + taken.flatMap { [$0.from, $0.path].compactMap { $0 } })
        else { return found }
        let texts = ReviewPatch(ReviewPatch.cleaned(text)).apart()
        for file in taken {
            // git calls a file it no longer tracks deleted while it is on disk
            guard let changes = texts[file.path].map(FileChanges.init), id != nil || file.mark != .modified || !changes.isDeletion else { continue }
            found[file.path] = changes
        }
        return found
    }

    // a file git tells no size of is not there
    private func sizes(of paths: [String], in commit: String) -> [String: Int] {
        guard !paths.isEmpty, let read = git(["--literal-pathspecs", "ls-tree", "-l", "-z", commit, "--"] + paths), read.status == 0 else { return [:] }
        // `mode type hash size<tab>path`
        return Self.fields(read.stdout).reduce(into: [:]) { sizes, field in
            let parts = field.split(separator: "\t", maxSplits: 1)
            if parts.count == 2, let size = parts[0].split(separator: " ").last.flatMap({ Int($0) }) { sizes[String(parts[1])] = size }
        }
    }

    private static func size(_ file: String) -> Int { (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int ?? 0 }

    private func headCommit() -> String? {
        guard let head = git(["rev-parse", "--verify", "--quiet", "HEAD"]), head.status == 0 else { return nil }
        return Self.text(head.stdout).trimmingCharacters(in: .newlines)
    }

    // a merge is compared with the branch it went into, and a first commit with nothing
    private func parent(of id: String) -> String {
        if let read = git(["rev-parse", "--verify", "--quiet", "\(id)^1"]), read.status == 0 { return Self.text(read.stdout).trimmingCharacters(in: .newlines) }
        let empty = git(["hash-object", "-t", "tree", "/dev/null"]).map { Self.text($0.stdout).trimmingCharacters(in: .newlines) }
        return empty ?? "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    }

    // what a commit of everything in the folder would hold; nil when git could not say
    private func working() -> [FolderChange.File]? {
        guard let others = git(["ls-files", "-z", "--others", "--exclude-standard"]), others.status == 0 else { return nil }
        let head = headCommit()
        var files: [FolderChange.File]
        if let head {
            guard let tracked = self.files([head]) else { return nil }
            files = tracked
        } else {
            guard let staged = git(["ls-files", "-z", "--cached"]), staged.status == 0 else { return nil }
            files = Self.fields(staged.stdout).map { .init(path: $0, mark: .added) }
        }
        files = files.map { file in
            var file = file
            file.stamp = locate(file.path).flatMap { BoundedFile.stamp(path: $0) }
            return file
        }
        let untracked = Self.fields(others.stdout).filter { !$0.hasSuffix("/") }.enumerated().map { index, path in
            let located = locate(path)
            var file = FolderChange.File(path: path, mark: .untracked)
            file.stamp = located.flatMap { BoundedFile.stamp(path: $0) }
            if index < Self.maxCounted, let lines = located.flatMap(Self.lines) { (file.added, file.removed) = (lines, 0) }
            return file
        }
        return (files + untracked).sorted { Self.key($0.path) < Self.key($1.path) }
    }

    // by folder, so each one's files stand together
    private static func key(_ path: String) -> (String, String) { (FileTree.parent(of: path), path) }

    private static func lines(_ file: String) -> Int? {
        guard case .success(let data) = BoundedFile.read(path: file, maxBytes: TextPage.maxBytes), !data.contains(0) else { return nil }
        return data.isEmpty ? 0 : data.reduce(data.last == 10 ? 0 : 1) { $1 == 10 ? $0 + 1 : $0 }
    }

    private func files(_ compared: [String]) -> [FolderChange.File]? {
        let form = ["diff", "-z", "--raw", "--numstat", "--no-abbrev", "-M", "--no-ext-diff", "--no-textconv", "--relative"]
        guard let found = git(form + compared + ["--", "."]), found.status == 0 else { return nil }
        var fields = Self.fields(found.stdout, empty: true)[...]
        return Self.files(&fields).sorted { Self.key($0.path) < Self.key($1.path) }
    }

    // MARK: - git's own text

    // a commit starts with a byte no field of git's holds, then its fields
    private static let log = ["log", "-z", "--no-show-signature", "--no-color", "--no-ext-diff", "--encoding=UTF-8", "--decorate=full",
                              "--format=%x01%H%x00%P%x00%D%x00%an%x00%ct%x00%s"]

    private static func isHash(_ text: String) -> Bool { (4...64).contains(text.count) && text.allSatisfy { $0.isASCII && $0.isHexDigit } }

    private static func fields(_ data: Data, empty: Bool) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: !empty).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func commits(_ data: Data) -> [FolderCommit] {
        var fields = fields(data, empty: true)[...], commits: [FolderCommit] = []
        while let first = fields.popFirst() {
            guard first.hasPrefix("\u{1}"), fields.count >= 5 else { continue }
            let head = Array(fields.prefix(5))
            fields = fields.dropFirst(5)
            var commit = FolderCommit(id: String(first.dropFirst()), parents: head[0].split(separator: " ").map(String.init), refs: refs(head[1]), author: head[2],
                                      date: Date(timeIntervalSince1970: TimeInterval(head[3]) ?? 0), title: head[4])
            commit.file = files(&fields).first
            commits.append(commit)
        }
        return commits
    }

    private static func refs(_ text: String) -> [FolderCommit.Ref] {
        text.components(separatedBy: ", ").compactMap { part in
            let isHead = part.hasPrefix("HEAD -> "), name = isHead ? String(part.dropFirst(8)) : part
            for (prefix, kind) in [("refs/heads/", FolderCommit.Ref.Kind.branch), ("refs/remotes/", .remote), ("tag: refs/tags/", .tag)] where name.hasPrefix(prefix) {
                return name.hasSuffix("/HEAD") && kind == .remote ? nil : .init(kind: kind, name: String(name.dropFirst(prefix.count)), isHead: isHead)
            }
            return nil
        }
    }

    // `--raw` names each file with its mark, `--numstat` names them again with their lines; a rename has two paths
    private static func files(_ fields: inout ArraySlice<String>) -> [FolderChange.File] {
        var files: [FolderChange.File] = [], places: [String: Int] = [:]
        while let next = fields.first, !next.hasPrefix("\u{1}") {
            fields.removeFirst()
            let field = next.hasPrefix("\n") ? String(next.dropFirst()) : next
            if field.hasPrefix(":") {
                guard let code = field.split(separator: " ").last?.first, let path = fields.popFirst() else { break }
                var file = FolderChange.File(path: path, mark: code == "A" ? .added : code == "D" ? .deleted : code == "U" ? .conflict : .modified)
                if code == "R" || code == "C", let new = fields.popFirst() {
                    file = FolderChange.File(path: new, mark: code == "R" ? .renamed : .added, from: code == "R" ? path : nil)
                }
                if places[file.path] == nil {
                    places[file.path] = files.count
                    files.append(file)
                }
                continue
            }
            let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            var path = String(parts[2])
            if path.isEmpty {
                fields.removeFirst(min(1, fields.count))
                path = fields.popFirst() ?? ""
            }
            guard let place = places[path] else { continue }
            (files[place].added, files[place].removed) = (Int(parts[0]), Int(parts[1]))
        }
        return files
    }
}
#endif
