import AppKit
import SwiftUI
import XCTest
@testable import agterm
@testable import ClaudeUsage

@MainActor
final class ClaudeUsageViewTests: XCTestCase {
    private func session(_ id: String, title: String = "", directory: String = "/work/shop", branch: String? = nil,
                         updatedAt: Date = .now, cost: Int = 0) -> UsageSession {
        UsageSession(id: id, directory: directory, title: title, branch: branch, startedAt: updatedAt, updatedAt: updatedAt,
                     active: false, prompts: 1, subagents: 0, usage: TokenUsage(), costMicros: cost, transcript: "", configuration: ClaudeConfiguration.defaultID)
    }

    func testBackLeavesTheOpenedSessionThenTheOpenedToolThenUsage() {
        let navigation = UsageNavigation()
        navigation.tab = .tools
        navigation.tool = "Bash"
        XCTAssertTrue(navigation.goBack())
        XCTAssertNil(navigation.tool)
        XCTAssertFalse(navigation.goBack())

        navigation.sessionTab = .context
        navigation.open(session("a"))
        XCTAssertEqual(navigation.tab, .sessions)
        XCTAssertEqual(navigation.sessionTab, .summary)
        XCTAssertTrue(navigation.goBack())
        XCTAssertNil(navigation.session)
    }

    func testAStatusBarClickShowsTheLimitsOfItsConfiguration() {
        let navigation = UsageNavigation()
        navigation.open(session("a"))
        navigation.showLimits(of: "books")
        XCTAssertEqual(navigation.tab, .limits)
        XCTAssertEqual(navigation.configuration, "books")
        XCTAssertNil(navigation.session)
    }

    func testSearchFindsEveryWordInAnyField() {
        let found = session("id-1", title: "Fix the login", directory: "/work/shop", branch: "feat-auth")
        for query in ["", "LOGIN", "shop fix", "feat-auth", "id-1"] { XCTAssertTrue(UsageSearch.matches(found, query), query) }
        XCTAssertFalse(UsageSearch.matches(found, "login blog"))
    }

    func testAClickOnAColumnSortsAndASecondClickTurnsTheOrderAround() {
        let now = Date(timeIntervalSince1970: 1_800_014_400)
        let sessions = [session("new", title: "Zebra", directory: "/work/a", updatedAt: now, cost: 5),
                        session("middle", title: "apple 10", directory: "/work/b", updatedAt: now.addingTimeInterval(-60), cost: 9),
                        session("old", title: "apple 9", directory: "/work/a", updatedAt: now.addingTimeInterval(-120), cost: 5)]
        var sort = UsageSort()
        func order() -> [String] { sort.apply(to: sessions.shuffled(), configurationName: \.id).map(\.id) }

        XCTAssertEqual(order(), ["new", "middle", "old"])
        sort.choose(.lastUsed)
        XCTAssertEqual(order(), ["old", "middle", "new"])
        sort.choose(.cost)
        XCTAssertEqual(order(), ["middle", "new", "old"])
        sort.choose(.cost)
        XCTAssertEqual(order(), ["new", "old", "middle"])
        sort.choose(.session)
        XCTAssertEqual(order(), ["old", "middle", "new"])
        sort.choose(.folder)
        XCTAssertEqual(order(), ["new", "old", "middle"])
        sort.choose(.configuration)
        XCTAssertEqual(order(), ["middle", "new", "old"])
    }

    func testTheTableFitsInTheNarrowestPage() throws {
        for width in stride(from: CGFloat(420), through: 1600, by: 20) {
            for hasConfiguration in [false, true] {
                let columns = UsageColumns(width: width, hasConfiguration: hasConfiguration)
                let taken = columns.shown.compactMap(columns.width).reduce(8, +) + columns.spacing * CGFloat(columns.shown.count)
                let margins = 2 * UsageRoom.margin
                XCTAssertGreaterThan(width - margins - taken, 75, "the session's title at \(width)")
            }
        }
        XCTAssertFalse(UsageColumns(width: 500, hasConfiguration: true).shown.contains(.configuration))
        XCTAssertTrue(UsageColumns(width: 900, hasConfiguration: true).shown.contains(.configuration))
    }

    func testTheDetailsOfASessionEndInsideThePageInTwoColumns() throws {
        let now = Date(timeIntervalSince1970: 1_800_014_400)
        let lane = SessionDetail.Lane(id: SessionDetail.Lane.main, name: "Main", startedAt: now.addingTimeInterval(-86400), endedAt: now)
        let tip = SessionDetail.Tip(kind: .manyCalls, title: "Bash calls", detail: "950 Bash calls", costMicros: 5, savingMicros: nil)
        let detail = SessionDetail(id: "a", lanes: [lane], turns: [], costMicros: 5, causes: [], tips: [tip])
        let opened = session(UUID().uuidString, directory: "/work/book-writing-agent/.claude/worktrees/wild-popping-kahan", branch: "author/romy-esterhall")
        let page = UsageSummaryView(session: opened, detail: detail, week: nil, showsDetails: true)
            .defaultScrollAnchor(.bottom).foregroundStyle(.black).background(.white).environment(\.colorScheme, .light)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: page)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)

        let scale = image.pixelsHigh / 200
        func hasText(_ rows: Range<Int>) -> Bool {
            rows.contains { y in (32 * scale ..< 500 * scale).contains { (image.colorAt(x: $0, y: y * scale)?.brightnessComponent ?? 1) < 0.5 } }
        }
        XCTAssertTrue(hasText(140 ..< 176))
        XCTAssertFalse(hasText(176 ..< 200), "the last line runs over the bottom margin")
    }

    func testTheLastUseNamesItsDayWhenItIsNotToday() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))
        func moment(daysAgo: Int) throws -> String {
            UsageTime.moment(try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: now)), now: now)
        }
        XCTAssertEqual(try moment(daysAgo: 0), UsageTime.clock(now))
        XCTAssertEqual(try moment(daysAgo: 1), "Yesterday, " + UsageTime.clock(now))
        XCTAssertTrue(try moment(daysAgo: 6).hasSuffix(", " + UsageTime.clock(now)))
        XCTAssertTrue(try moment(daysAgo: 400).contains("2025"))
        XCTAssertEqual(UsageTime.moment(now, isShort: true, now: now.addingTimeInterval(86400)), "Yesterday")
    }

    func testLimitNumbersWithoutASizeOfTheWeek() {
        func numbers(_ percent: Double) -> ClaudeLimitNumbers {
            let limit = UsageLimits.Limit(label: "Current week", scope: "all models", usedPercent: percent, resetsAt: nil)
            return ClaudeLimitNumbers(week: nil, plan: PlanState(limits: UsageLimits(limits: [limit], tips: [], readAt: .now), weekMicros: nil), now: .now)
        }
        XCTAssertEqual(numbers(0).today?.text, "0%")
        XCTAssertNil(numbers(40).today)
        XCTAssertEqual(numbers(40).week?.text, "40%")
        XCTAssertEqual(numbers(40).spoken("Books"), "Books: 40% of the week")
        XCTAssertEqual(ClaudeLimitNumbers(week: nil, plan: nil, now: .now).spoken("Books"), "Books: limits not read yet")
    }

    func testTheHoverCardClosesWithItsReason() throws {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = HoverCardView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        view.card = AnyView(Text("card").frame(width: 100, height: 40))
        window.contentView?.addSubview(view)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        func open() {
            view.mouseEntered(with: event)
            view.show()
            XCTAssertTrue(view.isCardShown)
        }
        view.show()
        XCTAssertFalse(view.isCardShown, "the pointer is not over the view")

        open()
        view.mouseExited(with: event)
        XCTAssertFalse(view.isCardShown)

        open()
        view.card = nil
        XCTAssertFalse(view.isCardShown)
        view.card = AnyView(Text("card"))

        open()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(view.isCardShown)

        open()
        view.removeFromSuperview()
        XCTAssertFalse(view.isCardShown)
        XCTAssertTrue(window.childWindows?.isEmpty ?? true)
    }
}
