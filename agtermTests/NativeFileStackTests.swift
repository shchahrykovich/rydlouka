import SwiftUI
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class NativeFileStackTests: HtmlPageTestCase {
    private func changes(_ path: String, lines: Int, at changed: Int) throws -> FileChanges {
        let rows = (1...lines).map { $0 == changed ? "-\(path) \($0)\n+\(path) new" : " \(path) \($0)" }.joined(separator: "\n")
        let patch = "diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -1,\(lines) +1,\(lines) @@\n\(rows)\n"
        struct Read: Encodable { let patch: Data }
        return try JSONDecoder().decode(FileChanges.self, from: JSONEncoder().encode(Read(patch: Data(patch.utf8))))
    }

    func testStepsClicksAndJumpsReachTheirFile() async throws {
        let names = ["a.txt", "b.txt", "c.txt"], (diff, parts) = FolderStack.joined([try changes("a.txt", lines: 60, at: 30), try changes("b.txt", lines: 90, at: 80),
                                                                                    try changes("c.txt", lines: 1, at: 1)])
        let files = try JSONDecoder().decode([FolderChange.File].self, from: JSONEncoder().encode(names.map { ["path": $0, "mark": "M"] }))
        let stack = NativeFileStack(zip(files, parts).map { NativeFileStack.Item(file: $0, parts: $1) })
        let page = try XCTUnwrap(registry.page(for: try openText("folder.txt", "x"), store: store) as? NativeTextPage)
        let view = try XCTUnwrap(page.view as? NativeTextView), model = FilesModel(theme: page.theme)
        page.changes = diff
        page.lay(stack) { FilesStackHeader(model: model, stack: stack, path: $0) }
        let window = try host(view)
        try await waitFor("the page loads") { self.current?.loadState == .loaded }

        page.foldAll(true)
        XCTAssertFalse(view.body.string.contains(".txt"))
        page.moveChange(forward: true)
        page.moveChange(forward: true)
        XCTAssertEqual(stack.folded, ["c.txt"])
        XCTAssertTrue(view.change.map { view.rowTop($0.lowerBound) >= view.visibleArea.minY && view.rowBottom($0.upperBound) <= view.visibleArea.maxY } == true)

        page.go(toFile: "a.txt")
        XCTAssertFalse(view.body.string.contains("a.txt 2\n"))
        let strip = try XCTUnwrap(view.cards?.strips(in: view.visibleArea).first)
        let press = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: view.body.convert(NSPoint(x: strip.frame.minX + 60, y: strip.frame.midY), to: nil),
                                                     modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        view.body.mouseDown(with: press)
        XCTAssertTrue(view.body.string.contains("a.txt 2\n"))
        XCTAssertFalse(view.body.string.contains("b.txt 2\n"))

        // the last file is too short to come to the top of the view
        page.go(toFile: "c.txt")
        try await waitFor("the last file is the current one") { stack.current == "c.txt" }
        XCTAssertTrue(view.body.string.hasSuffix("c.txt 1\nc.txt new\n"))
    }
}
