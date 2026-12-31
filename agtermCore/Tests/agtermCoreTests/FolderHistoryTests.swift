import Foundation
import Testing
@testable import agtermCore

struct FolderHistoryTests {
    @Test func historyKeepsToTheOpenedFolderAndFollowsRenames() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("agterm-history-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let top = FileTreeReader(root: base.path), root = base.path + "/sub"
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: base.appendingPathComponent(path)) }
        func git(_ arguments: String...) throws { try #require(top.git(["-c", "user.name=T", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + arguments)?.status == 0) }
        func commit(_ title: String) throws { try git("add", "-A"); try git("commit", "-q", "-m", title) }
        try git("init", "-q", "-b", "master")
        try write("sub/a.txt", "1\n2\n3\n4\n")
        try write("secret.txt", "one\n")
        try commit("first")
        try write("secret.txt", "two\n")
        try commit("outside")
        try fm.moveItem(atPath: root + "/a.txt", toPath: root + "/b.txt")
        try write("sub/b.txt", "1\n2\n3\n4\n5\n")
        try write("secret.txt", "three\n")
        try commit("renamed, with a comma, in it")
        try write("sub/new.txt", "x\ny")

        let owner = FolderOwner(folder: root)
        guard case .opened = owner.answer(.open(root: nil)) else { throw CancellationError() }
        func history(_ scope: FolderHistory.Scope, known: Int? = nil) throws -> (Int, FolderHistory?) {
            guard case .history(let version, let found) = owner.answer(.history(root: root, scope: scope, known: known)) else { throw CancellationError() }
            return (version, found)
        }
        let (version, read) = try history(.init()), found = try #require(read)
        #expect(found.commits.map(\.title) == ["renamed, with a comma, in it", "first"])
        #expect(found.commits[0].refs == [.init(kind: .branch, name: "master", isHead: true)])
        #expect(found.commits[0].parents == [found.commits[1].id])
        #expect(found.changed == 1 && !found.hasMore)
        #expect(try history(.init(), known: version).1 == nil)
        try git("remote", "add", "origin", "git@github.com-work:o/r.git")
        #expect(try history(.init()).1?.github == nil)
        try git("update-ref", "refs/remotes/origin/master", found.commits[1].id)
        let github = try #require(try history(.init()).1?.github)
        #expect(github.page(of: found.commits[1].id)?.absoluteString == "https://github.com/o/r/commit/" + found.commits[1].id)
        #expect(github.page(of: found.commits[0].id) == nil)
        #expect(GitHubRepository.page(of: root)?.absoluteString == "https://github.com/o/r")
        try git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/master")
        #expect(GitHubRepository.page(of: root)?.absoluteString == "https://github.com/o/r/tree/HEAD/sub")

        let file = try #require(try history(.init(file: "b.txt")).1).commits
        #expect(file.map(\.file?.path) == ["b.txt", "a.txt"])
        #expect(file[0].file.map { [$0.added, $0.removed] } == [1, 0])

        func change(_ id: String?) -> FolderChange? { if case .change(let change) = owner.answer(.change(root: root, commit: id)) { change } else { nil } }
        #expect(change(found.commits[0].id)?.files.map(\.path) == ["b.txt"])
        #expect(change(found.commits[1].id)?.files.map(\.mark) == [.added])
        #expect(change(nil)?.files.map { [$0.path, "\($0.added ?? -1)"] } == [["new.txt", "2"]])
        #expect(change("--output=x") == nil)
        func diff(_ id: String?, _ path: String) -> ReviewDiff? {
            guard case .file(let file) = owner.answer(.committed(root: root, commit: id, path: path)) else { return nil }
            return file.changes?.diff
        }
        #expect(diff(found.commits[0].id, "b.txt") != nil && diff(found.commits[1].id, "a.txt") != nil && diff(nil, "new.txt") != nil)
        #expect(diff(found.commits[0].id, "../secret.txt") == nil && diff(nil, "../secret.txt") == nil)

        func together(_ id: String?, _ paths: String...) -> [String: FileChanges] {
            if case .changes(let read) = owner.answer(.committedAll(root: root, commit: id, paths: paths)) { read } else { [:] }
        }
        try write("sub/b.txt", "1\n2\n3\n4\n6\n")
        // git reads a leading colon as a pattern, and then tells no size
        try write("sub/:large.txt", String(repeating: "0123456789abcde\n", count: FolderStack.maxBytes / 16 + 1))
        try git("add", "sub/:large.txt")
        try git("commit", "-q", "-m", "large", "--", "sub/:large.txt")
        let large = try #require(try history(.init()).1?.commits.first)
        #expect(large.title == "large" && together(large.id, ":large.txt").isEmpty)
        let past = together(found.commits[0].id, "b.txt", "../secret.txt"), now = together(nil, "b.txt", "new.txt", "../secret.txt")
        #expect(past.keys.sorted() == ["b.txt"] && now.keys.sorted() == ["b.txt", "new.txt"])
        #expect(past["b.txt"]?.diff?.text == diff(found.commits[0].id, "b.txt")?.text && now["b.txt"]?.diff?.text == diff(nil, "b.txt")?.text)
        #expect(together("--output=x", "b.txt").isEmpty)
    }

    @Test(arguments: [
        ("https://user:token@github.com/o/r.git", "o/r"), ("ssh://git@ssh.github.com:443/o/r.js.git", "o/r.js"), ("git@github.com:o/r/", "o/r"),
        ("https://github.com.evil.test/o/r", nil), ("https://github.com-evil.test/o/r", nil), ("git@gitlab.com:o/r.git", nil), ("/tmp/github.com/o/r", nil),
    ]) func onlyARepositoryOnGitHubHasAPageThere(remote: String, path: String?) {
        #expect(GitHubRepository(remotes: "origin\t\(remote) (fetch) [blob:none]\norigin\t\(remote) (push)")?.path == path)
    }

    @Test func aPathFromAnotherMachineStaysOnGitHub() {
        #expect(GitHubRepository(path: "../x").url() == nil && GitHubRepository(path: "o/r?x").url() == nil)
        #expect(GitHubRepository(path: "o/r").url(commit: "../../x") == nil)
    }

    @Test func eachFileOfAStackKeepsItsOwnLines() {
        func changes(_ path: String, _ text: String) -> FileChanges {
            FileChanges(Data("diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -1 +1 @@\n-old\n\\ No newline at end of file\n+\(text)\n\\ No newline at end of file".utf8))
        }
        let (diff, parts) = FolderStack.joined([changes("a", "one"), FileChanges(note: "binary file"), changes("b", "two")])
        #expect(parts == [0..<1, 1..<1, 1..<2] && diff.files.map(\.path) == ["a", "b"])
        let files = ["a", "b"].map { FolderChange.File(path: $0, mark: .modified, added: .max, removed: .max) }
        #expect(FolderStack.waits(files).count == 2)
    }

    // another machine writes the patch, and the page looks its files up by these numbers
    @Test(arguments: ["diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,9 +1,9 @@\n-old\n+new\n", "@@ -1,9 +1,9 @@\ndiff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-old\n+new\n"])
    func aBrokenPatchNeverNamesAFileTheJoinedDiffLacks(broken: String) {
        let whole = FileChanges(Data("diff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-old\n+new\n".utf8))
        let (diff, parts) = FolderStack.joined([whole, FileChanges(Data(broken.utf8)), whole])
        #expect(parts.count == 3 && parts.allSatisfy { $0.upperBound <= diff.files.count })
    }

    @Test func countsFromAnotherMachineNeverOverflowTheTotal() {
        let files = [Int.max, Int.max, -1].map { FolderChange.File(path: "a", mark: .modified, added: $0, removed: Int.min) }
        let change = FolderChange(commit: nil, body: "", files: files)
        #expect(change.total(\.added) == Int.max && change.total(\.removed) == 0)
    }

    @Test func aMergeOpensALaneThatEndsAtTheForkedCommit() {
        func commit(_ id: String, _ parents: String...) -> FolderCommit {
            FolderCommit(id: id, parents: parents, refs: [], author: "", date: .distantPast, title: "")
        }
        let rows = FolderGraph.rows([commit("m", "b", "s"), commit("s", "a"), commit("b", "a"), commit("a")])
        #expect(rows == [.init(lane: 0, above: [], below: [0, 1], past: []), .init(lane: 1, above: [1], below: [1], past: [0]),
                         .init(lane: 0, above: [0], below: [1], past: [1]), .init(lane: 1, above: [1], below: [], past: [])])
    }
}
