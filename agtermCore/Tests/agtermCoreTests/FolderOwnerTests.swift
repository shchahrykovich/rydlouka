import Foundation
import Testing
@testable import agtermCore

struct FolderOwnerTests {
    @Test func aViewerReadsNothingOutsideTheOpenedFolder() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("agterm-folder-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let root = base.path + "/open", png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try fm.createDirectory(atPath: root + "/docs", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: root + "/sub/.git", withIntermediateDirectories: true)
        for file in ["open/a.png", "secret.png", "open/sub/.git/b.png"] { try png.write(to: base.appendingPathComponent(file)) }
        try fm.createSymbolicLink(atPath: root + "/out.png", withDestinationPath: base.path + "/secret.png")
        try fm.createSymbolicLink(atPath: root + "/up", withDestinationPath: base.path)
        try fm.createSymbolicLink(atPath: root + "/in.png", withDestinationPath: "a.png")
        let owner = FolderOwner(folder: root)
        guard case .opened = owner.answer(.open(root: nil)) else { throw CancellationError() }
        func file(_ path: String) -> String? {
            guard case .file(let file) = owner.answer(.file(root: root, path: path, showsDiff: false)) else { return nil }
            return file.path
        }

        #expect(file("a.png") != nil && file("in.png") != nil)
        #expect(owner.content(root + "/a.png") != nil)
        for refused in ["out.png", "up/secret.png", "../secret.png", "docs/../../secret.png", "sub/.git/b.png", ""] {
            #expect(file(refused) == nil, "\(refused)")
            #expect(owner.content(root + "/" + refused) == nil, "\(refused)")
        }
        let cards = base.path + "/cards.json"
        for (card, opens) in [("in.png", true), ("out.png", false), ("up/secret.png", false)] {
            try Data(#"[{"kind": "remark", "text": "x", "path": "\#(card)", "lines": null}]"#.utf8).write(to: URL(fileURLWithPath: cards))
            let source = try? ReviewSource.read(ReviewOpenRequest(kind: .folder, file: root, path: root, cards: cards), in: base)
            #expect((source != nil) == opens, "\(card)")
        }
        for other in [base.path, "/"] {
            guard case .failed = owner.answer(.open(root: other)) else { throw CancellationError() }
            guard case .failed = owner.answer(.list(root: other, scope: .init(open: [], ignored: true), known: nil, shown: nil)) else { throw CancellationError() }
        }
    }

    @Test func aFolderThatGoesAwayIsNotReadAsAnEmptyOne() throws {
        let fm = FileManager.default, base = fm.temporaryDirectory.appendingPathComponent("agterm-folder-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let root = base.path + "/open"
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: URL(fileURLWithPath: root + "/a.txt"))
        let owner = FolderOwner(folder: root)
        _ = owner.answer(.open(root: nil))
        func files() -> [String]? {
            guard case .listed(_, let listing?, _) = owner.answer(.list(root: root, scope: .init(open: [], ignored: false), known: nil, shown: nil)) else { return nil }
            return listing.entries.map(\.path)
        }
        #expect(files() == ["a.txt"])
        try fm.moveItem(atPath: root, toPath: base.path + "/away")
        #expect(files() == nil)
        #expect(files() == nil)
        try fm.moveItem(atPath: base.path + "/away", toPath: root)
        #expect(files() == ["a.txt"])
    }

    @Test func editsReplaceNothingAndStayInTheFolder() throws {
        let fm = FileManager.default, base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("agterm-folder-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let root = base.path + "/open", outside = base.path + "/secret.txt"
        try fm.createDirectory(atPath: root + "/docs", withIntermediateDirectories: true)
        func write(_ file: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: file)) }
        func text(_ path: String) -> String? { fm.contents(atPath: root + "/" + path).map { String(decoding: $0, as: UTF8.self) } }
        try write(root + "/a.txt", "a")
        try write(root + "/docs/b.txt", "b")
        try write(outside, "secret")
        try fm.createSymbolicLink(atPath: root + "/up", withDestinationPath: base.path)
        try #require(FileTreeReader(root: root).git(["init", "-q"])?.status == 0)
        let remote = FolderOwner(folder: root), local = FolderOwner(folder: root, takesAnyFile: true)
        for owner in [remote, local] { guard case .opened = owner.answer(.open(root: nil)) else { throw CancellationError() } }
        func edit(_ edit: FolderEdit, _ owner: FolderOwner? = nil) -> String? {
            if case .edited(let path) = (owner ?? remote).answer(.edit(root: root, edit)) { path ?? "gone" } else { nil }
        }

        for path in ["a.txt", "../new", "up/new", ".git/new", "docs/../../new", ""] { #expect(edit(.newFile(path)) == nil, "\(path)") }
        for name in ["docs", "../x", "x/y", ".git", ""] { #expect(edit(.rename("a.txt", name: name)) == nil, "\(name)") }
        for path in ["", ".git", "up/secret.txt", "../secret.txt"] { #expect(edit(.trash(path)) == nil, "\(path)") }
        #expect(edit(.paste([outside], into: "", moves: false)) == nil && edit(.paste([root + "/up/secret.txt"], into: "", moves: true)) == nil)
        #expect(edit(.paste([root + "/docs"], into: "docs", moves: true)) == nil && edit(.paste([root + "/a.txt"], into: "up", moves: false)) == nil)
        #expect(fm.fileExists(atPath: outside) && text("a.txt") == "a")

        #expect(edit(.paste([outside], into: "docs", moves: false), local) == "docs/secret.txt")
        #expect(edit(.paste([root + "/a.txt"], into: "", moves: false)) == "a copy.txt" && edit(.paste([root + "/a.txt"], into: "", moves: false)) == "a copy 2.txt")
        try write(root + "/docs/a.txt", "other")
        #expect(edit(.paste([root + "/a copy.txt", root + "/a.txt"], into: "docs", moves: true)) == nil)
        #expect(text("docs/a.txt") == "other" && text("a copy.txt") == "a")
        #expect(edit(.paste([root + "/a copy.txt"], into: "docs", moves: true)) == "docs/a copy.txt" && text("a copy.txt") == nil)
        #expect(edit(.rename("a.txt", name: "A.txt")) == "A.txt" && edit(.rename("up", name: "link")) == "link")
        #expect(try fm.contentsOfDirectory(atPath: root).contains("A.txt") && fm.fileExists(atPath: outside))

        // git lists no empty folder
        #expect(edit(.newFolder("docs/empty")) == "docs/empty")
        _ = remote.answer(.open(root: root))
        guard case .found(let entry?) = remote.answer(.find(root: root, path: "docs/empty")) else { throw CancellationError() }
        #expect(entry.kind == .folder)

        try FileTreeReader.trash(root + "/A.txt", to: base.path + "/Trash")
        #expect(text("A.txt") == nil && fm.fileExists(atPath: base.path + "/Trash/files/A.txt"))
    }

    @Test func renamesAreLookedForAgainOnlyWhenAFileThatCouldBeOneChanged() throws {
        let fm = FileManager.default, base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("agterm-folder-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let searches = Locked(0)
        let reader = FileTreeReader(root: base.path) { arguments in
            if arguments.contains("-M") { searches.withLock { $0 += 1 } }
            return HostIdentity.runBounded(arguments)
        }
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: base.appendingPathComponent(path)) }
        func git(_ arguments: String...) throws { try #require(reader.git(["-c", "user.name=T", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + arguments)?.status == 0) }
        func marks() throws -> [String: String] {
            let listing = try reader.list(try reader.place().get(), .init(open: [], ignored: false)).get()
            return Dictionary(uniqueKeysWithValues: listing.entries.compactMap { entry in entry.mark.map { (entry.path, $0.rawValue + (entry.from ?? "")) } })
        }
        try git("init", "-q", "-b", "master")
        try write("a.txt", "1\n2\n3\n4\n")
        try write("c.txt", "one\n")
        try git("add", "-A")
        try git("commit", "-q", "-m", "first")

        try write("c.txt", "two\n")
        #expect(try marks() == ["c.txt": "M"])
        #expect(searches.withLock { $0 } == 0)
        try git("mv", "a.txt", "b.txt")
        try write("b.txt", "1\n2\n3\n4\n5\n")
        #expect(try marks() == ["b.txt": "Ra.txt", "c.txt": "M"])
        try write("new.txt", "x\n")
        #expect(try marks() == ["b.txt": "Ra.txt", "c.txt": "M", "new.txt": "U"])
        #expect(searches.withLock { $0 } == 1)
        try write("b.txt", "nothing like it was before\n")
        #expect(try marks() == ["a.txt": "D", "b.txt": "A", "c.txt": "M", "new.txt": "U"])
    }
}
