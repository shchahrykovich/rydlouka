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
        XCTAssertEqual(browser.rows.map(\.level), [0, 1, 2, 0])
        browser.toggle(path("a"))
        XCTAssertEqual(browser.rows.map(\.entry.name), ["a", "README.md"])
        browser.show(path("gone.txt"))
        XCTAssertEqual(browser.selected, path("a/b/c.txt"))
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
        for name in ["a.bin", "gone.txt"] {
            let failed = await FolderDocument.load(path(name))
            guard case .failure = failed else { return XCTFail("\(name): \(failed)") }
        }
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
