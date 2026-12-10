import SwiftUI
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AutomationsPageTests: ChatTestCase {
    private typealias Fixture = AutomationFixture

    private func snapshot() -> AutomationSnapshot {
        let midnight = Calendar.current.startOfDay(for: Date())
        var failed = Fixture.run("deps.900", .failed, at: midnight.addingTimeInterval(-9 * 3600), session: "s")
        failed.report = .init(failed: true, note: "2 tests fail after the update of the parser, see docs/deps.md")
        var asking = Fixture.run("review.901", .running, at: Date().addingTimeInterval(-200), session: "r")
        (asking.terminal, asking.asks) = ("review", "Bash: git push")
        let frequent = (0 ..< 300).map { (number: Int) -> AutomationRun in
            let start = Date(timeIntervalSinceNow: -300 * Double(number + 1))
            return Fixture.run("every-5-min.\(number)", number == 40 ? .failed : .succeeded, at: start)
        }
        let jobs = [Fixture.node("deps", "0 15 * * *", kind: .claude, last: failed), Fixture.node("every-5-min", "*/5 * * * *", last: frequent[0]),
                    Fixture.node("needs-key", "@daily", secrets: ["API_KEY": "api-key"], allowed: false),
                    Fixture.node("review", "@random 2/day", kind: .claude, active: asking),
                    Fixture.node("web", "@always", monitor: .init(state: .stopped, restarts: 5, message: "it failed 5 times in a row"))]
        return Fixture.snapshot(jobs, runs: [asking] + (frequent + [failed]).sorted { $0.at > $1.at })
    }

    private func render(_ name: String, width: CGFloat = 1180, _ change: (AutomationsPlace) -> Void = { _ in }, snapshot: AutomationSnapshot?) throws -> NSBitmapImageRep {
        let automations = AutomationCenter(directory: stateDir, program: SilentProgram(), version: "1")
        snapshot.map(automations.take)
        let place = AutomationsPlace()
        change(place)
        let page = AutomationsPage(center: automations, place: place, store: store, actions: actions)
            .foregroundStyle(.white).background(Color(white: 0.16)).environment(\.colorScheme, .dark)
        XCTAssertLessThanOrEqual(NSHostingController(rootView: page).sizeThatFits(in: NSSize(width: width, height: 760)).width, width, "\(name) is cut")
        let host = NSHostingView(rootView: page)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 760)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let picture = XCTAttachment(image: NSImage(cgImage: try XCTUnwrap(bitmap.cgImage), size: host.bounds.size))
        (picture.name, picture.lifetime) = (name, .keepAlways)
        add(picture)
        return bitmap
    }

    func testEveryTabFits() throws {
        let snapshot = snapshot()
        for width in [940.0, 1180] {
            for tab in AutomationsPlace.Tab.allCases { _ = try render("\(tab.rawValue) \(Int(width))", width: width, { $0.tab = tab }, snapshot: snapshot) }
        }
        _ = try render("Day", { $0.span = .day }, snapshot: snapshot)
        for job in ["needs-key", "every-5-min", "review"] { _ = try render("Job \(job)", { ($0.tab, $0.job) = (.jobs, job) }, snapshot: snapshot) }
        _ = try render("Log", { $0.log = snapshot.runs[3] }, snapshot: snapshot)
        _ = try render("Empty", snapshot: nil)
    }

    func testBackLeavesTheLogFirst() {
        let place = AutomationsPlace()
        XCTAssertFalse(place.goBack())
        place.log = Fixture.run("a.1", .succeeded)
        XCTAssertTrue(place.goBack())
        XCTAssertNil(place.log)
    }

    func testALongLogIsCutAndAMissingOneSaysSo() throws {
        let file = stateDir.appendingPathComponent("long.log")
        try ("first\n" + String(repeating: "x", count: AutomationLogView.limit) + "\u{1B}[31m\nlast\n").write(to: file, atomically: true, encoding: .utf8)
        let (text, isCut) = AutomationLogView.read(file.path)
        XCTAssertTrue(isCut && text.hasSuffix("x\nlast\n") && !text.contains("first"))
        XCTAssertTrue(AutomationLogView.read("/nowhere").text.contains("is gone"))
    }
}
