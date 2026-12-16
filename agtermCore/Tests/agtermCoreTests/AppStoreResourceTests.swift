import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreResourceTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func app(_ store: AppStore, _ start: ResourceStart = .click, open: Bool = true) throws -> Session {
        let workspace = store.workspaces.first { !$0.isRoot } ?? store.addWorkspace(name: "books")
        let rule = ResourceRule(start: start, command: "uv run price-archive", directory: "/books", shell: "/bin/zsh")
        return try store.addTerminalApp(rule: rule, at: ResourcePlace(workspace: workspace.id, opens: open), now: self.start).get()
    }

    @Test func onlyAnUnusedAppStopsAndItsRowStartsTheCommandInANewTerminal() throws {
        let store = makeStore()
        let shown = try app(store), busy = try app(store), idle = try app(store), always = try app(store, .always)
        let surface = SpySurface()
        idle.surface = surface
        store.setAgentIndicator(AgentIndicator(status: .active), forSession: busy.id)
        let pane = idle.paneIdentity

        #expect(store.stopIdleResources(inUse: [shown.id], now: start + 14 * 60) == [])
        #expect(store.stopIdleResources(inUse: [shown.id], now: start + 15 * 60) == [idle.id])

        #expect(surface.teardownCount == 1)
        #expect(idle.resource?.stopped == .idle)
        #expect(idle.paneIdentity != pane)
        #expect(![shown, busy, always].contains { $0.isStopped })
        store.selectSession(idle.id)
        #expect(!idle.isStopped)
        #expect(idle.initialCommand?.contains("uv run price-archive") == true)
        #expect(store.stopIdleResources(inUse: [], now: start + 16 * 60) == [])
    }

    @Test func anAppThatEndsKeepsItsRowAndOneThatAlwaysRunsStartsAgainUnlessItEndsAtOnce() throws {
        let store = makeStore()
        let once = try app(store), always = try app(store, .always)

        #expect(store.closePrimaryPane(once.id, now: start + 60) == .stopped)
        #expect(store.closePrimaryPane(always.id, now: start + 60) == .respawned)
        #expect(!always.isStopped)
        #expect(store.closePrimaryPane(always.id, now: start + 60.1) == .stopped)

        #expect(store.session(withID: once.id)?.resource?.stopped == .ended)
        #expect(always.resource?.stopped == .ended)
    }

    @Test func aRestartStartsWhatItsRuleSaysAndKeepsThePageInItsFolder() throws {
        let store = makeStore()
        let waiting = try app(store, open: false), always = try app(store, .always)
        let workspace = try #require(store.workspace(forSession: waiting.id))
        let folder = try store.addFolder("/tmp", toWorkspace: workspace.id).get()
        let url = try #require(URL(string: "https://stats.example.com/today"))
        let page = try store.addPage(url, rule: ResourceRule(idleMinutes: nil), at: ResourcePlace(workspace: workspace.id, folder: folder.id, opens: true)).get()
        store.selectSession(always.id)
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(store.snapshot()))

        let restored = makeStore()
        restored.restore(from: snapshot, launchRestore: true)

        #expect(restored.session(withID: waiting.id)?.resource?.stopped == .waiting)
        let running = try #require(restored.session(withID: always.id))
        #expect(!running.isStopped && !running.wasRestored)
        #expect(running.initialCommand?.contains("while :") == true)
        let stopped = try #require(restored.session(withID: page.id))
        #expect(stopped.isStopped && stopped.pageURL == url && stopped.folderID == folder.id)
        restored.selectSession(page.id)
        #expect(!stopped.isStopped && stopped.htmlOverlayActive)
    }

    @Test func closingAnAppFromThePhoneStopsItAndKeepsItsRow() throws {
        let store = makeStore()
        let session = try app(store)
        let closed = try store.closeSessionChecked(session.id, expectCompanions: []).get().closed
        #expect(closed.isEmpty && store.session(withID: session.id)?.resource?.stopped == .user)
    }

    @Test func closingASessionDoesNotStartTheStoppedRowThatGetsSelected() throws {
        let store = makeStore()
        let stopped = try app(store, open: false), open = try app(store)

        store.closeSession(open.id)

        #expect(stopped.isStopped)
    }

    @Test func removingAShownJobReturnsToTheTerminalAndMovingItKeepsItShown() throws {
        let store = makeStore()
        let (books, other) = (store.addWorkspace(name: "books"), store.addWorkspace(name: "other"))
        let link = try store.addAutomation("nightly", toWorkspace: books.id).get()
        store.showAutomation(link.id)
        #expect(store.moveAutomation(link.id, toWorkspace: other.id))
        let moved = try #require(store.shownAutomationID)
        #expect(store.windowView == .automation && store.automation(withID: moved)?.workspace.id == other.id)
        store.removeAutomation(moved)
        #expect(store.windowView == .terminal && store.shownAutomationID == nil)
    }
}
