import XCTest

@MainActor
final class ControlWindowViewUITests: ControlAPITestCase {
    private func treeTop() -> [String: Any]? {
        ((try? sendCommand(#"{"cmd":"tree"}"#))?["result"] as? [String: Any])?["tree"] as? [String: Any]
    }

    private func windowView() -> String? { treeTop()?["windowView"] as? String }

    private func sessionCount() -> Int {
        (treeTop()?["workspaces"] as? [[String: Any]])?.reduce(0) { $0 + (($1["sessions"] as? [[String: Any]])?.count ?? 0) } ?? -1
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    func testWindowViewCommandShowsTheViewUntilASessionIsSelected() throws {
        XCTAssertEqual(windowView(), "terminal")
        let response = try sendCommand(#"{"cmd":"window.view","args":{"mode":"automations"}}"#)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual((response["result"] as? [String: Any])?["text"] as? String, "automations")
        XCTAssertTrue(element("window-view-automations").waitForExistence(timeout: 10))
        XCTAssertEqual(windowView(), "automations")

        _ = try sendCommand(#"{"cmd":"session.select","target":"\#(try activeSessionID())"}"#)
        XCTAssertTrue(poll(until: self.windowView() == "terminal", timeout: 5))
        XCTAssertTrue(poll(until: !self.element("window-view-automations").exists, timeout: 5))
    }

    func testWindowViewRejectsAnUnknownView() throws {
        let response = try sendCommand(#"{"cmd":"window.view","args":{"mode":"dashboard"}}"#)
        XCTAssertEqual(response["ok"] as? Bool, false)
        XCTAssertEqual(windowView(), "terminal")
    }

    func testSidebarMenuRowOpensItsViewAndEscapeReturnsToTheTerminal() throws {
        let usage = app.buttons["sidebar-menu-usage"]
        XCTAssertTrue(usage.waitForExistence(timeout: 10))
        usage.click()
        XCTAssertTrue(poll(until: self.windowView() == "usage", timeout: 5))
        XCTAssertTrue(element("window-view-usage").waitForExistence(timeout: 5))

        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(poll(until: self.windowView() == "terminal", timeout: 5))
    }

    func testClickingTheSelectedSessionRowReturnsToTheTerminal() throws {
        let router = app.buttons["sidebar-menu-router"]
        XCTAssertTrue(router.waitForExistence(timeout: 10))
        router.click()
        XCTAssertTrue(poll(until: self.windowView() == "router", timeout: 5))

        app.staticTexts["session-row"].firstMatch.click()
        XCTAssertTrue(poll(until: self.windowView() == "terminal", timeout: 5))
    }

    func testSearchRowOpensTheSessionPalette() throws {
        let search = app.buttons["sidebar-menu-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.click()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5), "Search should open the Go to Session palette")
    }

    func testStatusBarCountsSessionsAndBothElementsHideWithTheirSettings() throws {
        let count = element("status-bar-sessionCount")
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        let before = sessionCount()
        XCTAssertEqual(count.label, before == 1 ? "1 session" : "\(before) sessions")

        _ = try sendCommand(#"{"cmd":"session.new"}"#)
        XCTAssertTrue(poll(until: count.label == "\(before + 1) sessions", timeout: 8), "label: \(count.label)")

        try relaunch(withSettings: #"{"hiddenInterfaceElements":["statusBar","sidebarMenu"]}"#)
        XCTAssertFalse(element("status-bar-sessionCount").waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["sidebar-menu-search"].exists)
    }
}
