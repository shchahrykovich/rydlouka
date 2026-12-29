import agtermCore
import Darwin
import Foundation
import Testing
@testable import RouterServer

struct RouterFolderTests {
    /// site/ with index.html, a.txt, sub/ (no index), .git/config, .env, and links: out to the parent folder,
    /// in to a.txt, dot to .git.
    private let top: TemporaryFolder
    private let site: String

    init() throws {
        top = try TemporaryFolder()
        for (path, text) in [("site/index.html", "<h1>home</h1>"), ("site/a.txt", "abcdef"), ("site/sub/b c.html", "b"),
                             ("site/.git/config", "secret"), ("site/.env", "secret"), ("outside.txt", "secret")] {
            try top.write(text, to: path)
        }
        site = top.url.appendingPathComponent("site").path
        for (link, target) in [("out", top.url.path), ("in", site + "/a.txt"), ("dot", site + "/.git")] {
            try FileManager.default.createSymbolicLink(atPath: site + "/" + link, withDestinationPath: target)
        }
    }

    private func real(_ path: String) -> String {
        guard let resolved = realpath(site + path, nil) else { return "missing" }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func answer(_ request: String) -> RouterFolderAnswer { FolderFiles.answer(folder: site, request: request) }

    @Test func filesFoldersAndIndex() {
        #expect(answer("/") == .file(real("/index.html")))
        #expect(answer("/a.txt") == .file(real("/a.txt")))
        #expect(answer("/sub/b%20c.html") == .file(real("/sub/b c.html")))
        #expect(answer("/in") == .file(real("/a.txt")))
        #expect(answer("/sub") == .addSlash)
        #expect(answer("") == .addSlash)
        #expect(answer("/nope.html") == .notFound)
        #expect(answer("/a.txt/x") == .notFound)
    }

    @Test func folderWithoutIndexIsListedWithoutHiddenNames() throws {
        #expect(answer("/sub/") == .listing([.init(name: "b c.html", isFolder: false)]))
        try FileManager.default.removeItem(atPath: site + "/index.html")
        #expect(answer("/") == .listing([.init(name: "sub", isFolder: true), .init(name: "a.txt", isFolder: false), .init(name: "in", isFolder: false)]))
    }

    @Test(arguments: [
        "/.env", "/.git/config", "/%2egit/config", "/../outside.txt", "/sub/../../outside.txt", "/%2e%2e/outside.txt",
        "/sub%2f..%2f..%2foutside.txt", "/out/outside.txt", "/dot/config", "/a.txt%00", "/%ff", "/a%", "/a%zz", "/..%5coutside.txt",
    ])
    func whatIsNotServedIsNotFound(_ request: String) {
        #expect(answer(request) == .notFound)
    }

    @Test func missingFolderIsReported() {
        guard case .folderGone = FolderFiles.answer(folder: site + "/nope", request: "/") else { Issue.record("not reported"); return }
        #expect(FolderFiles.answer(folder: site + "/a.txt", request: "/") == .folderGone("it is not a folder"))
    }

    @Test func folderTheSystemRefusesIsDenied() throws {
        #expect(chmod(top.url.path, 0) == 0)
        defer { chmod(top.url.path, 0o700) }
        guard case .denied = answer("/") else { Issue.record("not denied"); return }
    }

    @Test func listingLinksAreEscaped() {
        let page = RouterPage.listing(path: "/docs/x%20y/", entries: [.init(name: "a b#<c>.html", isFolder: false), .init(name: "d", isFolder: true)], isTop: false)
        #expect(page.body.contains("<a href=\"./a%20b%23%3Cc%3E.html\">a b#&lt;c&gt;.html</a>"))
        #expect(page.body.contains("<a href=\"./d/\">d/</a>"))
        #expect(page.body.contains("<a href=\"../\">"))
        #expect(page.body.contains("Index of /docs/x y/"))
    }

    @Test(arguments: [("a.html", "text/html; charset=utf-8"), ("a.js", "text/javascript; charset=utf-8"), ("a.json", "application/json"),
                      ("a.PNG", "image/png"), ("a.wasm", "application/wasm"), ("a", "application/octet-stream")])
    func contentType(_ name: String, _ type: String) {
        #expect(FolderFiles.contentType(name) == type)
    }

    // MARK: over HTTP

    private func get(_ path: String, method: String = "GET", headers: String = "", routePath: String? = nil) async throws -> String {
        let server = RouterServer()
        let port = try await server.openHTTP([LocalRoute(host: "site", path: routePath, target: "file://\(site)", note: "my pages")])
        let answer = try await RawClient.get(path, host: "site.localhost", port: port, method: method, headers: headers)
        await server.close()
        return answer
    }

    @Test func pageIsServedWithItsTypeAndAlwaysAskedAgain() async throws {
        let answer = try await get("/")
        #expect(answer.hasPrefix("HTTP/1.1 200") && answer.hasSuffix("\r\n\r\n<h1>home</h1>"))
        for header in ["content-type: text/html; charset=utf-8", "content-length: 13", "cache-control: no-cache"] {
            #expect(answer.contains(header))
        }
    }

    @Test func headHasTheLengthButNoBody() async throws {
        let answer = try await get("/a.txt", method: "HEAD")
        #expect(answer.contains("content-length: 6") && answer.hasSuffix("\r\n\r\n"))
    }

    @Test func pathRouteMapsItsPathToTheFolder() async throws {
        #expect(try await get("/docs/a.txt", routePath: "/docs").hasSuffix("abcdef"))
        let redirect = try await get("/docs?x=1", routePath: "/docs")
        #expect(redirect.hasPrefix("HTTP/1.1 307") && redirect.contains("location: /docs/?x=1\r\n"))
    }

    @Test(arguments: [("bytes=1-3", "bytes 1-3/6", "bcd"), ("bytes=4-", "bytes 4-5/6", "ef"), ("bytes=-2", "bytes 4-5/6", "ef"), ("bytes=2-99", "bytes 2-5/6", "cdef")])
    func rangeGivesAPart(_ range: String, _ contentRange: String, _ body: String) async throws {
        let answer = try await get("/a.txt", headers: "Range: \(range)\r\n")
        #expect(answer.hasPrefix("HTTP/1.1 206") && answer.contains("content-range: \(contentRange)\r\n") && answer.hasSuffix("\r\n\r\n\(body)"))
    }

    @Test func otherRanges() async throws {
        #expect(try await get("/a.txt", headers: "Range: bytes=9-\r\n").hasPrefix("HTTP/1.1 416"))
        for range in ["bytes=0-1,3-4", "bytes=3-1", "lines=1-2", "bytes=-"] {
            #expect(try await get("/a.txt", headers: "Range: \(range)\r\n").hasPrefix("HTTP/1.1 200"), "\(range)")
        }
    }

    @Test func unchangedFileIsNotSentAgain() async throws {
        let first = try await get("/a.txt")
        func header(_ name: String) throws -> String {
            let line = try #require(first.split(separator: "\r\n").first { $0.hasPrefix(name + ": ") })
            return String(line.dropFirst(name.count + 2))
        }
        #expect(try await get("/a.txt", headers: "If-None-Match: \(header("etag"))\r\n").hasPrefix("HTTP/1.1 304"))
        #expect(try await get("/a.txt", headers: "If-Modified-Since: \(header("last-modified"))\r\n").hasPrefix("HTTP/1.1 304"))
        try top.write("ABCDEF", to: "site/a.txt")
        #expect(try await get("/a.txt", headers: "If-None-Match: \(header("etag"))\r\n").hasSuffix("ABCDEF"))
    }

    @Test func pagesForWhatCannotBeServed() async throws {
        #expect(try await get("/.env").hasPrefix("HTTP/1.1 404"))
        let post = try await get("/", method: "POST", headers: "Content-Length: 0\r\n")
        #expect(post.hasPrefix("HTTP/1.1 405") && post.contains("allow: GET, HEAD"))
        try FileManager.default.removeItem(atPath: site)
        let gone = try await get("/")
        #expect(gone.hasPrefix("HTTP/1.1 502") && gone.contains("my pages"))
    }

    @Test func pipeInTheFolderIsNotOpened() async throws {
        #expect(mkfifo(site + "/pipe", 0o600) == 0)
        #expect(try await get("/pipe").hasPrefix("HTTP/1.1 404"))
    }

    @Test func largeFileArrivesWhole() async throws {
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try data.write(to: URL(fileURLWithPath: site + "/big.bin"))
        let server = RouterServer()
        let port = try await server.openHTTP([LocalRoute(host: "site", target: "file://\(site)")])
        let url = try #require(URL(string: "http://site.localhost:\(port)/big.bin"))
        #expect(try await URLSession.shared.data(from: url).0 == data)
        await server.close()
    }
}
