import Foundation
import Testing
@testable import agtermCore

@MainActor
struct WindowViewTests {
    private func storeWithTwoSessions() -> (AppStore, Session, Session) {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let first = store.addSession(toWorkspace: workspace.id, cwd: "/tmp")!
        let second = store.addSession(toWorkspace: workspace.id, cwd: "/tmp")!
        _ = store.selectSession(first.id)
        return (store, first, second)
    }

    @Test func aNewStoreShowsTheTerminal() {
        #expect(makeStore().windowView == .terminal)
    }

    @Test func theMenuListsEveryViewButTheTerminal() {
        #expect(WindowView.menuViews == [.automations, .usage, .router])
    }

    @Test func selectingAnotherSessionReturnsToTheTerminal() {
        let (store, _, second) = storeWithTwoSessions()
        store.setWindowView(.usage)
        _ = store.selectSession(second.id)
        #expect(store.windowView == .terminal)
    }

    @Test func reselectingTheActiveSessionReturnsToTheTerminal() {
        let (store, first, _) = storeWithTwoSessions()
        store.setWindowView(.router)
        _ = store.selectSession(first.id)
        #expect(store.windowView == .terminal)
    }

    @Test func aSelectionChangeOutsideSelectSessionReturnsToTheTerminal() {
        let (store, _, second) = storeWithTwoSessions()
        store.setWindowView(.automations)
        store.selectedSessionID = second.id
        #expect(store.windowView == .terminal)
    }

    @Test func autoFollowIsHeldOnceWhileAMenuViewIsShown() {
        let (store, _, _) = storeWithTwoSessions()
        store.setWindowView(.automations)
        #expect(store.autoFollowSuppressionCount == 1)
        store.setWindowView(.usage)
        #expect(store.autoFollowSuppressionCount == 1)
        store.setWindowView(.terminal)
        #expect(store.autoFollowSuppressionCount == 0)
        store.setWindowView(.terminal)
        #expect(store.autoFollowSuppressionCount == 0)
    }

    @Test func theTreeReportsTheView() {
        let (store, _, _) = storeWithTwoSessions()
        #expect(store.controlTree(paneForeground: { _ in nil }).windowView == "terminal")
        store.setWindowView(.router)
        #expect(store.controlTree(paneForeground: { _ in nil }).windowView == "router")
    }

    @Test func theTreeRoundTripsTheViewAndOmitsItWhenAbsent() throws {
        var tree = ControlTree(workspaces: [])
        let empty = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tree)) as? [String: Any]
        #expect(empty?["windowView"] == nil)
        tree.windowView = "usage"
        let decoded = try JSONDecoder().decode(ControlTree.self, from: JSONEncoder().encode(tree))
        #expect(decoded.windowView == "usage")
    }
}

@MainActor
struct ControlDispatcherWindowViewTests {
    @Test(arguments: WindowView.allCases)
    func windowViewRoutesTheViewAndWindow(_ view: WindowView) async {
        let actions = MockControlActions()
        actions.nextWindowViewResponse = ControlResponse(ok: true, result: ControlResult(text: view.rawValue))

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .windowView, args: ControlArgs(mode: view.rawValue, window: "win")))

        #expect(response == ControlResponse(ok: true, result: ControlResult(text: view.rawValue)))
        #expect(actions.calls == [.windowView(view, window: "win")])
    }

    @Test(arguments: [nil, "", "dashboard", "Usage"] as [String?])
    func windowViewRejectsAMissingOrUnknownViewWithoutCallingActions(_ raw: String?) async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .windowView, args: ControlArgs(mode: raw)))

        #expect(response == ControlResponse(ok: false, error: "window.view requires a view: terminal|automations|usage|router"))
        #expect(actions.calls.isEmpty)
    }
}
