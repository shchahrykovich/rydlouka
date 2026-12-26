import XCTest
@testable import agterm

@MainActor
final class FolderOpenerTests: XCTestCase {
    func testFinderIsNeverAskedToOpenAPackageBecauseItWouldRunIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-opener-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Tool.app", "plain"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("Tool.app"))
        let chosen = FolderOpener.chosenID
        FolderOpener.chosenID = nil
        defer { FolderOpener.chosenID = chosen }

        var opened: [String] = []
        for name in ["Tool.app", "link", "plain"] {
            _ = try? await FolderOpener.open(root.appendingPathComponent(name).path) { folder, _ in opened.append(folder.lastPathComponent) }
        }
        XCTAssertEqual(opened, ["plain"])
    }
}
