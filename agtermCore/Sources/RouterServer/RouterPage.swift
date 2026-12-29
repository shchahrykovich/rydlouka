import agtermCore
import Foundation
import NIOHTTP1

/// A page the router writes itself: an error, a folder listing, or the list of routes.
struct RouterPage {
    let status: HTTPResponseStatus
    var headers: HTTPHeaders = ["content-type": "text/html; charset=utf-8", "cache-control": "no-store"]
    let body: String

    init(_ status: HTTPResponseStatus, title: String, html: String) {
        self.status = status
        body = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>\(Self.escape(title))</title><style>
        :root{color-scheme:light dark}body{font:15px/1.5 -apple-system,system-ui,sans-serif;max-width:42rem;margin:4rem auto;padding:0 1.25rem}
        h1{font-size:1.3rem}code{font:13px ui-monospace,monospace}ul{padding-left:1.1rem}li{margin:.2rem 0}small{opacity:.65}
        </style></head><body><h1>\(Self.escape(title))</h1>\(html)</body></html>
        """
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func code(_ text: String) -> String { "<code>\(escape(text))</code>" }

    private static func note(_ route: LocalRoute) -> String {
        route.note.isEmpty ? "" : "<p>Note: \(escape(route.note))</p>"
    }

    static func routes(_ table: RouteTable, ports: RouterPorts) -> RouterPage {
        RouterPage(.ok, title: "Routes", html: list(table, ports: ports))
    }

    static func noRoute(host: String, table: RouteTable, ports: RouterPorts) -> RouterPage {
        RouterPage(.notFound, title: "No route for this name", html: "<p>\(code(host)) leads nowhere.</p>" + list(table, ports: ports))
    }

    private static func list(_ table: RouteTable, ports: RouterPorts) -> String {
        guard !table.isEmpty else { return "<p>There are no routes yet.</p>" }
        let items = table.routes.map { route in
            let address = route.address(ports: ports)
            let name = route.kind == .http ? "<a href=\"\(escape(address))\">\(escape(address))</a>" : code(address)
            return "<li>\(name) <small>\(escape(route.folder ?? route.target))</small></li>"
        }
        return "<ul>\(items.joined())</ul>"
    }

    static func noAnswer(host: String, route: LocalRoute, reason: String) -> RouterPage {
        RouterPage(.badGateway, title: "The server does not answer",
                   html: "<p>\(code(host + (route.path ?? ""))) leads to \(code(route.target)): \(escape(reason)).</p>" + note(route))
    }

    static func listing(path: String, entries: [RouterFolderAnswer.Entry], isTop: Bool) -> RouterPage {
        var items = isTop ? "" : "<li><a href=\"../\">../</a></li>"
        for entry in entries {
            let slash = entry.isFolder ? "/" : ""
            // ./ keeps a name with a colon from being read as a scheme
            items += "<li><a href=\"./\(linkName(entry.name))\(slash)\">\(escape(entry.name))\(slash)</a></li>"
        }
        if entries.isEmpty { items += "<li>This folder is empty.</li>" }
        var page = RouterPage(.ok, title: "Index of \(FolderFiles.decode(path) ?? path)",
                              html: "<ul>\(items)</ul><p><small>Add an index.html to show a page here.</small></p>")
        page.headers.replaceOrAdd(name: "cache-control", value: "no-cache")
        return page
    }

    static func linkName(_ name: String) -> String {
        name.utf8.map { byte in
            let character = Character(UnicodeScalar(byte))
            return byte < 0x80 && (character.isLetter || character.isNumber || "-._~".contains(character))
                ? String(character) : String(format: "%%%02X", byte)
        }.joined()
    }

    static func noFile(address: String, folder: String) -> RouterPage {
        RouterPage(.notFound, title: "No such file", html: "<p>\(code(address)) is not a file in \(code(folder)).</p>"
            + "<p>Names that start with a dot are not served, and neither are links that lead out of the folder.</p>")
    }

    static func refusedFile(address: String, folder: String, reason: String) -> RouterPage {
        RouterPage(.forbidden, title: "Cannot read this file",
                   html: "<p>\(code(address)) is in \(code(folder)), but reading it failed: \(escape(reason)).</p>"
                       + "<p>macOS protects Desktop, Documents, Downloads and iCloud Drive. Use a folder outside them, "
                       + "or allow Rydlouka in System Settings &gt; Privacy &amp; Security.</p>")
    }

    static func noFolder(route: LocalRoute, folder: String, reason: String) -> RouterPage {
        RouterPage(.badGateway, title: "The folder is not there",
                   html: "<p>\(code(route.fullName + (route.path ?? ""))) serves \(code(folder)), but it cannot be opened: "
                       + "\(escape(reason)).</p>" + note(route))
    }

    static func onlyReading() -> RouterPage {
        var page = RouterPage(.methodNotAllowed, title: "Only GET and HEAD",
                              html: "<p>This name serves the files of a folder. It only answers GET and HEAD.</p>")
        page.headers.add(name: "allow", value: "GET, HEAD")
        return page
    }

    static func notSupported() -> RouterPage {
        RouterPage(.notImplemented, title: "Not supported", html: "<p>CONNECT is not supported here.</p>")
    }
}
