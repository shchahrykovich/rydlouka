import AVFoundation
import SwiftUI
import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class FolderBrowserTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-browser-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("a/b"), withIntermediateDirectories: true)
        try write("# Title", to: "README.md")
        try write("deep", to: "a/b/c.txt")
    }

    override func tearDown() async throws {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func write(_ text: String, to name: String) throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func path(_ name: String) -> String { root.appendingPathComponent(name).path }

    func testItStartsWithTheReadmeAndFollowsTheDisk() async throws {
        let browser = FolderBrowser(root: root.path)
        await browser.refresh()
        XCTAssertEqual(browser.selected, path("README.md"))
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "README.md"])

        try write("new", to: "new.txt")
        await browser.refresh()
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "new.txt", "README.md"])
        XCTAssertEqual(browser.revision, 0)

        try write("# Another title", to: "README.md")
        await browser.refresh()
        XCTAssertEqual(browser.revision, 1)
        await browser.refresh()
        XCTAssertEqual(browser.revision, 1)
    }

    func testShowingADeepFileOpensTheTreeDownToIt() async {
        let browser = FolderBrowser(root: root.path)
        browser.show(path("a/b/c.txt"))
        await browser.refresh()
        XCTAssertEqual(browser.selected, path("a/b/c.txt"))
        XCTAssertEqual(browser.rows.map(\.level), [0, 1, 0])
        browser.toggle(path("a"))
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "README.md"])
        browser.show(path("gone.txt"))
        XCTAssertEqual(browser.selected, path("a/b/c.txt"))
    }

    func testAFolderThatWasReadWhileClosedOpens() async throws {
        try write("one", to: "a/1.txt")
        let browser = FolderBrowser(root: root.path)
        await browser.refresh()
        browser.toggle(path("a"))
        await browser.refresh()
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "c.txt", "1.txt", "README.md"])
    }

    func testLeavingAnEditSavesItAndNeverOverTheTextOfAnotherProgram() async throws {
        try write("one", to: "a.txt")
        let browser = FolderBrowser(root: root.path)
        browser.show(path("a.txt"))
        await browser.edit()
        browser.editor?.type("mine")
        browser.show(path("README.md"))
        XCTAssertEqual(FileSave.read(path("a.txt")), "mine")
        XCTAssertNil(browser.editor)

        browser.show(path("a.txt"))
        await browser.edit()
        browser.editor?.type("mine again")
        try write("theirs", to: "a.txt")
        browser.show(path("README.md"))
        XCTAssertEqual(browser.selected, path("a.txt"))
        XCTAssertEqual(browser.editor?.text, "mine again")
        XCTAssertEqual(FileSave.read(path("a.txt")), "theirs")
        browser.editor?.keepMine()
        XCTAssertTrue(browser.leaveEditor())
        XCTAssertEqual(FileSave.read(path("a.txt")), "mine again")
    }

    func testEachKindOfFileGetsItsPage() async throws {
        try write("a,b", to: "a.csv")
        try write("<h1>x</h1>", to: "a.html")
        try Data([0, 1, 2, 0, 255]).write(to: root.appendingPathComponent("a.bin"))
        let markdown = await FolderDocument.load(path("README.md"))
        guard case .page(_, .markdown) = markdown else { return XCTFail("\(markdown)") }
        let table = await FolderDocument.load(path("a.csv"))
        guard case .page(_, .text) = table else { return XCTFail("\(table)") }
        let page = await FolderDocument.load(path("a.html"))
        XCTAssertEqual(page, .file)
        let binary = await FolderDocument.load(path("a.bin"))
        XCTAssertEqual(binary, .preview)
        let failed = await FolderDocument.load(path("gone.txt"))
        guard case .failure = failed else { return XCTFail("\(failed)") }
    }

    func testAFileTooLargeForTextAndABrokenPictureGoToQuickLook() async throws {
        try Data(count: TextPage.maxBytes + 1).write(to: root.appendingPathComponent("big.log"))
        try write("not a picture", to: "a.png")
        for name in ["big.log", "a.png"] {
            let document = await FolderDocument.load(path(name))
            XCTAssertEqual(document, .preview, name)
        }
    }

    func testAWebDocumentNeverGoesToQuickLook() async throws {
        for name in ["a.webarchive", "a.mhtml", "a.mht", "a.xhtml", "a.xht", "a.shtml", "a.xml", "a.WebArchive", "a.svg", "a.html", "a.webloc", "a.eml", "a.epub"] {
            try Data([0, 255, 0, 255]).write(to: root.appendingPathComponent(name))
            let document = await FolderDocument.load(path(name))
            guard case .failure = document else { return XCTFail("\(name): \(document)") }
        }
        try FileManager.default.createSymbolicLink(atPath: path("notes.bin"), withDestinationPath: path("a.webarchive"))
        let link = await FolderDocument.load(path("notes.bin"))
        guard case .failure = link else { return XCTFail("\(link)") }
    }

    func testASoundGetsThePlayerAndABrokenVideoQuickLook() async throws {
        try makeSound("a.wav")
        try Data([0, 255, 0, 255]).write(to: root.appendingPathComponent("a.mp4"))
        let sound = await FolderDocument.load(path("a.wav"))
        XCTAssertEqual(sound, .media)
        let broken = await FolderDocument.load(path("a.mp4"))
        XCTAssertEqual(broken, .preview)
    }

    func testThePlayerStopsWhenAnotherFileIsShown() throws {
        try makeSound("a.wav")
        let view = FolderPreviewView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.show(.media, of: path("a.wav"), revision: 0)
        let player = try XCTUnwrap(view.player?.player)
        XCTAssertEqual(player.rate, 0, "a file is not played before the user asks")
        view.show(.media, of: path("a.wav"), revision: 0)
        XCTAssertIdentical(view.player?.player, player)
        player.play()
        view.show(.preview, of: path("README.md"), revision: 0)
        XCTAssertEqual(player.rate, 0)
        XCTAssertNil(view.player)
        XCTAssertNotNil(view.quickLook)
        view.clear()
        XCTAssertTrue(view.subviews.isEmpty)
    }

    func testQuickLookIsTakenAwayInAndOutsideAWindow() async throws {
        try makeSound("a.wav")
        for isInWindow in [false, true] {
            for pause in [0, 300] {
                weak var gone: NSView?
                let view = FolderPreviewView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
                if isInWindow {
                    let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = view
                    window.orderFront(nil)
                    self.window = window
                }
                for name in ["README.md", "a.wav"] {
                    view.show(.preview, of: path(name), revision: 0)
                    gone = view.quickLook
                    XCTAssertNotNil(gone)
                    try await Task.sleep(for: .milliseconds(pause))
                }
                view.removeFromSuperview()
                view.clear()
                XCTAssertTrue(view.subviews.isEmpty)
                window?.close()
                window = nil
                let deadline = Date().addingTimeInterval(30)
                while gone != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertNil(gone, "window: \(isInWindow), pause: \(pause)")
            }
        }
    }

    private func makeSound(_ name: String) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
        buffer.frameLength = 8000
        try AVAudioFile(forWriting: root.appendingPathComponent(name), settings: format.settings).write(from: buffer)
    }

    func testAFileMovedToTheTrashLeavesItsPlaceToTheNextOne() async throws {
        for name in ["a/1.txt", "a/2.txt"] { try write(name, to: name) }
        let browser = FolderBrowser(root: root.path)
        browser.show(path("a/1.txt"))
        await browser.refresh()
        let remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }

        try browser.trash(path("a/1.txt"), with: remove)
        XCTAssertEqual(browser.selected, path("a/2.txt"))
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "c.txt", "2.txt", "README.md"])
        try browser.trash(path("a/2.txt"), with: remove)
        XCTAssertNil(browser.selected)
    }

    func testAFolderMovedToTheTrashTakesTheShownFileWithIt() async throws {
        let browser = FolderBrowser(root: root.path)
        browser.show(path("a/b/c.txt"))
        await browser.refresh()
        try browser.trash(path("a"), with: { try FileManager.default.removeItem(at: $0) })
        XCTAssertEqual(browser.rows.map(\.entry.name), ["README.md"])
        XCTAssertEqual(browser.selected, path("README.md"))
        XCTAssertTrue(browser.expanded.isEmpty)
    }

    func testAFileThatCannotBeMovedStaysInTheList() async throws {
        let browser = FolderBrowser(root: root.path)
        await browser.refresh()
        XCTAssertThrowsError(try browser.trash(path("README.md"), with: { _ in throw CocoaError(.fileWriteNoPermission) }))
        XCTAssertEqual(browser.selected, path("README.md"))
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "README.md"])
    }

    func testANewFileIsShownInAFolderThatSharedALineWithItsOnlyFile() async throws {
        let browser = FolderBrowser(root: root.path)
        await browser.refresh()
        browser.toggle(path("a"))
        await browser.refresh()
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "c.txt", "README.md"])

        try browser.make(.file, named: "d.txt", in: path("a/b"))
        XCTAssertEqual(browser.selected, path("a/b/d.txt"))
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "b", "c.txt", "d.txt", "README.md"])
        try browser.make(.folder, named: "new", in: root.path)
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "b", "c.txt", "d.txt", "new", "README.md"])
        XCTAssertEqual(browser.selected, path("a/b/d.txt"))
    }

    /// A pipe like the `.env` of 1Password: each reader gets the contents from the program behind it.
    private func makePipe(_ name: String, serving text: String) throws {
        let path = path(name)
        XCTAssertEqual(mkfifo(path, 0o600), 0)
        serve(text, to: path)
    }

    private func serve(_ text: String, to path: String) {
        let write: @Sendable () -> Void = {
            guard let pipe = FileHandle(forWritingAtPath: path) else { return }
            try? pipe.write(contentsOf: Data(text.utf8))
            try? pipe.close()
        }
        Thread.detachNewThread(write)
    }

    func testAPipeIsShownAsAFile() async throws {
        try makePipe(".env", serving: "KEY=value\n")
        let env = await FolderDocument.load(path(".env"))
        guard case .page(let html, .text) = env else { return XCTFail("\(env)") }
        XCTAssertTrue(html.contains("KEY=value"))
        try makePipe("notes.md", serving: "# Notes\n")
        let notes = await FolderDocument.load(path("notes.md"))
        guard case .page(_, .markdown) = notes else { return XCTFail("\(notes)") }
    }

    func testAPipeIsReadAgainOnlyWhenItIsChosenAgain() async throws {
        try makePipe(".env", serving: "KEY=value\n")
        let browser = FolderBrowser(root: root.path)
        browser.show(path(".env"))
        await browser.refresh()
        _ = await FolderDocument.load(path(".env"))
        await browser.refresh()
        XCTAssertEqual(browser.revision, 0)
        unlink(path(".env"))
        XCTAssertEqual(mkfifo(path(".env"), 0o600), 0)
        await browser.refresh()
        XCTAssertEqual(browser.revision, 0)

        browser.show(path(".env"))
        XCTAssertEqual(browser.revision, 1)
    }

    func testAnHtmlFileHasItsStyleAndNeverRunsItsCode() async throws {
        try write("h1 { color: rgb(1, 2, 3); }", to: "look.css")
        try write("""
        <html><head><link rel="stylesheet" href="look.css"></head><body><h1>Hi</h1><script>document.body.innerHTML = "ran"</script></body></html>
        """, to: "page.html")
        let seen = try await read("(e => e ? e.textContent + ' ' + getComputedStyle(e).color : '')(document.querySelector('h1'))",
                                  from: "page.html", until: "Hi rgb(1, 2, 3)")
        XCTAssertEqual(seen, "Hi rgb(1, 2, 3)")
    }

    func testATextFileIsShownWithoutABarOfControls() async throws {
        try write("let a = 1\n", to: "a.swift")
        let seen = try await read("""
        (() => {
          const code = document.querySelector('#agterm-page pre'), bar = document.querySelector('.agterm-bar');
          return code ? code.textContent.trim() + ' ' + code.getBoundingClientRect().top + ' ' + (bar ? bar.offsetHeight : 0) : '';
        })()
        """, from: "a.swift", until: "let a = 1 0 0")
        XCTAssertEqual(seen, "let a = 1 0 0")
    }

    private func read(_ script: String, from name: String, until expected: String) async throws -> String? {
        let view = FolderFileView(file: path(name), root: root.path, revision: 0,
                                  theme: HtmlOverlayTheme(background: "#000000", foreground: "#ffffff", dark: true), onShow: { _ in }, onClose: {})
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window

        var seen: String?
        let deadline = Date().addingTimeInterval(30)
        while seen != expected, Date() < deadline {
            host.layoutSubtreeIfNeeded()
            if let page = webView(in: host) {
                seen = try? await page.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient) as? String
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return seen
    }

    private func webView(in view: NSView) -> WKWebView? {
        (view as? WKWebView) ?? view.subviews.lazy.compactMap { self.webView(in: $0) }.first
    }
}
