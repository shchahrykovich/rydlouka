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

    @Test func theMenuListsTheViewsInOrder() {
        #expect(WindowView.menuViews == [.chat, .automations, .usage, .router])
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

    @Test func theChatOfTheMenuIsTheCommonOne() {
        let (store, _, _) = storeWithTwoSessions()
        store.setWindowView(.chat)
        #expect(store.shownChat == .common)
        let channel = ShownChat(number: 3, workspace: store.workspaces[0].id)
        store.showChat(channel)
        #expect(store.windowView == .chat && store.shownChat == channel)
        #expect(store.controlTree(paneForeground: { _ in nil }).shownChat == 3)
        #expect(store.autoFollowSuppressionCount == 1)
        store.setWindowView(.usage)
        #expect(store.shownChat == nil)
    }

    @Test func aChannelGoesAwayWithItsWorkspace() {
        let (store, _, _) = storeWithTwoSessions()
        let other = store.addWorkspace(name: "other")
        store.showChat(ShownChat(number: 3, workspace: other.id))
        store.removeWorkspace(other.id)
        #expect(store.windowView == .terminal && store.shownChat == nil)
        let empty = store.addWorkspace(name: "empty")
        store.setWindowView(.chat)
        store.removeWorkspace(empty.id)
        #expect(store.windowView == .chat)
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
    @Test(arguments: WindowView.commandViews)
    func windowViewRoutesTheViewAndWindow(_ view: WindowView) async {
        let actions = MockControlActions()
        actions.nextWindowViewResponse = ControlResponse(ok: true, result: ControlResult(text: view.rawValue))

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .windowView, args: ControlArgs(mode: view.rawValue, window: "win")))

        #expect(response == ControlResponse(ok: true, result: ControlResult(text: view.rawValue)))
        #expect(actions.calls == [.windowView(view, window: "win")])
    }

    @Test(arguments: [nil, "", "dashboard", "Usage", "folder"] as [String?])
    func windowViewRejectsAMissingOrUnknownViewWithoutCallingActions(_ raw: String?) async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .windowView, args: ControlArgs(mode: raw)))

        #expect(response == ControlResponse(ok: false, error: "window.view requires a view: terminal|chat|automations|usage|router"))
        #expect(actions.calls.isEmpty)
    }
}
