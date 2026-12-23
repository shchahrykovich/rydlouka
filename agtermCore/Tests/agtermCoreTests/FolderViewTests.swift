import Foundation
import Testing
@testable import agtermCore

struct FileSaveTests {
    private func inFolder(_ body: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-save-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.path)
    }

    @Test func textAnotherProgramWroteIsNotOverwritten() throws {
        try inFolder { folder in
            let file = folder + "/a.txt"
            try "theirs".write(toFile: file, atomically: true, encoding: .utf8)
            #expect(throws: FileSave.Failure.changed) { try FileSave.write("mine", to: file, expecting: "old") }
            #expect(throws: FileSave.Failure.changed) { try FileSave.write("mine", to: file, expecting: nil) }
            #expect(throws: FileSave.Failure.changed) { try FileSave.write("mine", to: folder + "/gone.txt", expecting: "old") }
            #expect(FileSave.read(file) == "theirs")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["a.txt"])
        }
    }

    @Test func aSaveKeepsLinksAndPermissions() throws {
        try inFolder { folder in
            let manager = FileManager.default
            let (script, link, twin) = (folder + "/run.sh", folder + "/link.sh", folder + "/twin.sh")
            try "old".write(toFile: script, atomically: true, encoding: .utf8)
            try manager.setAttributes([.posixPermissions: 0o750], ofItemAtPath: script)
            try manager.createSymbolicLink(atPath: link, withDestinationPath: script)

            try FileSave.write("new", to: link, expecting: "old")
            #expect(try manager.destinationOfSymbolicLink(atPath: link) == script)
            #expect(FileSave.read(script) == "new")
            #expect(try manager.attributesOfItem(atPath: script)[.posixPermissions] as? Int == 0o750)

            try manager.linkItem(atPath: script, toPath: twin)
            try FileSave.write("newer", to: script, expecting: "new")
            #expect(FileSave.read(twin) == "newer")
        }
    }
}

struct FolderGitTests {
    @Test func aNameWithSpacesKeepsItsKindAndItsLines() {
        let raw = [":100644 100644 a b M", "a b.txt", ":100644 000000 a 0 D", "old/x", ":000000 100644 0 b A", "p.png",
                   "3\t1\ta b.txt", "0\t9\told/x", "-\t-\tp.png"].joined(separator: "\0") + "\0"
        #expect(FolderGit.changes(Data(raw.utf8), top: "/r") == [
            FolderChange(path: "/r/a b.txt", kind: .changed, added: 3, removed: 1),
            FolderChange(path: "/r/old/x", kind: .deleted, added: 0, removed: 9),
            FolderChange(path: "/r/p.png", kind: .added),
        ])
    }
}

#if canImport(Darwin)
extension FolderGitTests {
    @Test func readingARepositoryRunsNoProgramItNamesAndTakesNoBranchForAnOption() throws {
        let program = try #require(FolderGit.programs.first(where: FileManager.default.isExecutableFile(atPath:)))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-git-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func git(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = ["-C", root.path, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "\(arguments)")
        }
        let file = root.appendingPathComponent("a.txt")
        try git("init", "-q", "-b", "work")
        try "* filter=own".write(to: root.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try "one\n".write(to: file, atomically: true, encoding: .utf8)
        try git("add", "-A")
        try git("commit", "-q", "-m", "one")
        try git("update-ref", "refs/heads/--all", "HEAD")
        try git("update-ref", "refs/remotes/origin/--all", "HEAD")
        try git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/--all")
        try git("commit", "-q", "--allow-empty", "-m", "two")
        let mark = root.appendingPathComponent(".git/ran").path
        try git("config", "filter.own.clean", "touch '\(mark)'; cat")
        try git("config", "filter.own.required", "true")
        try git("config", "log.showSignature", "true")
        try "two\n".write(to: file, atomically: true, encoding: .utf8)

        let changes = try #require(FolderGit.read(root.path))
        #expect(changes.uncommitted.map(\.path) == [file.path])
        #expect(changes.main == "--all")
        #expect(changes.worktrees.map(\.commits) == [1])
        let change = try #require(changes.uncommitted.first)
        #expect(FolderGit.patch(of: change, in: root.path, since: nil).contains("+two"))
        #expect(!FileManager.default.fileExists(atPath: mark))
    }
}

struct FolderSizesTests {
    @Test func aFileWithTwoNamesCountsOnceAndALinkIsNotFollowed() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("agterm-sizes-\(UUID().uuidString)").resolvingSymlinksInPath().path
        defer { try? manager.removeItem(atPath: root) }
        try manager.createDirectory(atPath: root + "/a", withIntermediateDirectories: true)
        try Data(count: 1 << 20).write(to: URL(fileURLWithPath: root + "/a/big"))
        try manager.linkItem(atPath: root + "/a/big", toPath: root + "/twin")
        try manager.createSymbolicLink(atPath: root + "/loop", withDestinationPath: root)

        var sizes = try #require(FolderSizes.count(root))
        #expect((1 << 20 ..< 2 << 20).contains(sizes.total))
        #expect(sizes.largest(under: root).count(where: { $0.bytes >= 1 << 20 }) == 1)
        sizes.remove(root + "/a")
        sizes.remove(root + "/twin")
        #expect(sizes.total < 1 << 20)
    }
}
#endif
