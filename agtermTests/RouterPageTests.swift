import AppKit
import RouterServer
import SwiftUI
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class RouterPageTests: XCTestCase {
    private func node(_ host: String, _ target: String, kind: LocalRoute.Kind = .http, note: String = "", problem: String? = nil) -> ControlRouteNode {
        var route = LocalRoute(host: host, target: target)
        (route.kind, route.note) = (kind, note)
        return ControlRouteNode(route: route, address: "http://\(host).localhost", online: problem == nil, problem: problem)
    }

    func testTheFilterLooksInWhatARowShows() {
        let folder = node("report.shop", "file://\(NSHomeDirectory())/Projects/shop/Out", note: "The weekly report")
        for query in ["", "  ", "SHOP", "report.shop.localhost", "~/projects", "out folder", "weekly shop"] { XCTAssertTrue(folder.matches(query), query) }
        for query in ["blog", "shop blog", "file://", "http", "tcp"] { XCTAssertFalse(folder.matches(query), query) }
        let server = node("wiki", "http://localhost:5190", note: "hidden", problem: "Not answering: nothing listens on port 5190")
        for query in ["5190", "not answering"] { XCTAssertTrue(server.matches(query), query) }
        XCTAssertFalse(server.matches("hidden"), "the row shows the problem in place of the note")
        XCTAssertTrue(node("db.shop", "tcp://127.0.0.1:5432", kind: .tcp).matches("tcp 5432"))
    }

    func testAFilterShowsFoldedProjectsAndKeepsTheFolds() {
        var place = RouterPlace()
        place.toggle("shop")
        XCTAssertFalse(place.isOpen("shop"))
        place.query = "sh"
        XCTAssertTrue(place.isOpen("shop"))
        place.toggle("shop")
        XCTAssertFalse(place.isOpen("shop"))
        place.query = "sho"
        XCTAssertTrue(place.isOpen("shop"), "a new filter shows what it finds")
        place.query = ""
        XCTAssertFalse(place.isOpen("shop"))
        XCTAssertTrue(place.isOpen("blog"))
    }

    func testThePageShowsOnlyWhatTheFilterFinds() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("router-page-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = WindowLibrary(directory: directory)
        let router = Router(configuration: .init(directory: directory.appendingPathComponent("router"), ports: RouterPorts(http: 0, https: nil)))
        for host in ["blog", "report.shop", "shop"] { _ = try await router.add(LocalRoute(host: host, target: "file://\(directory.path)")) }
        let all = try picture("All", router, query: "", AppActions(library: library))
        let some = try picture("Filtered", router, query: "shop", AppActions(library: library))
        let none = try picture("Nothing", router, query: "no such route", AppActions(library: library))
        XCTAssertTrue(all > some && some > none, "the lists are \(all), \(some) and \(none) points tall")
        await router.stop()
    }

    /// Keeps a picture of the page and returns how far down it draws.
    private func picture(_ name: String, _ router: Router, query: String, _ actions: AppActions) throws -> Int {
        var place = RouterPlace()
        place.query = query
        let page = RouterPage(router: router, place: .constant(place), actions: actions)
            .foregroundStyle(.white).background(Color(white: 0.16)).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: page)
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let attachment = XCTAttachment(image: NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: host.bounds.size))
        (attachment.name, attachment.lifetime) = (name, .keepAlways)
        add(attachment)
        func brightness(_ x: Int, _ y: Int) -> CGFloat { bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0 }
        let background = brightness(bitmap.pixelsWide - 4, bitmap.pixelsHigh - 4)
        let scale = bitmap.pixelsHigh / 600
        let last = (0 ..< bitmap.pixelsHigh).last { y in stride(from: 30 * scale, to: 400 * scale, by: 2).contains { abs(brightness($0, y) - background) > 0.2 } }
        return (last ?? 0) / scale
    }
}
