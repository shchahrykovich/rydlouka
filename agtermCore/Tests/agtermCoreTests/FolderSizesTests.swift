import Foundation
import Testing
@testable import agtermCore

struct FolderSizesTests {
    @Test func aFileWithTwoNamesCountsOnceAndALinkIsNotFollowed() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("agterm-sizes-\(UUID().uuidString)").resolvingSymlinksInPath().path
        defer { try? manager.removeItem(atPath: root) }
        try manager.createDirectory(atPath: root + "/a", withIntermediateDirectories: true)
        try Data(count: 1 << 20).write(to: URL(fileURLWithPath: root + "/a/big"))
        try manager.linkItem(atPath: root + "/a/big", toPath: root + "/twin")
        try manager.createSymbolicLink(atPath: root + "/loop", withDestinationPath: root)

        let owner = FolderOwner(folder: root)
        guard case .opened = owner.answer(.open(root: nil)),
              case .sized(let sizes) = owner.answer(.sizes(root: root, .init(open: ["a"], folder: "gone", again: true))) else {
            Issue.record("the folder was not counted")
            return
        }
        #expect((1 << 20 ..< 2 << 20).contains(sizes.total))
        #expect(sizes.largest.count(where: { $0.bytes >= 1 << 20 }) == 1)
        #expect(sizes.folder.isEmpty)
        #expect(sizes.lines(open: ["a"]).first { $0.item.path == "a" }?.isOpen == true)
        // another machine gets the same through JSON
        #expect(try JSONDecoder().decode(FolderSized.self, from: JSONEncoder().encode(sizes)) == sizes)
    }
}
