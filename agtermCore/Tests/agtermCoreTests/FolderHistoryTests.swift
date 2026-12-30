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
