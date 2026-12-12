import Foundation
import Testing
@testable import agtermCore

@MainActor
struct WorkspaceAgingTests {
    @Test func aFoldedUnusedWorkspaceMovesDownOnceAndStaysDownWhenUsedAgain() throws {
        let store = makeStore()
        var now = Date(timeIntervalSince1970: 1_000_000)
        store.workspaceClock = { now }
        let day: TimeInterval = 24 * 60 * 60
        let (a, b, c, d) = (store.addWorkspace(name: "a"), store.addWorkspace(name: "b", collapsed: true),
                            store.addWorkspace(name: "c", collapsed: true), store.addWorkspace(name: "d", collapsed: true))
        store.selectSession(try #require(store.addSession(toWorkspace: a.id, cwd: "/a")).id)
        store.setWorkspaceExpanded(a.id, expanded: false)
        let names = { store.namedWorkspaces.map(\.name) }
        #expect(store.sinkUnusedWorkspaces().isEmpty)

        now += 2 * day
        store.setWorkspaceExpanded(d.id, expanded: true)
        store.setWorkspaceExpanded(d.id, expanded: false)
        now += 1.5 * day
        #expect(store.sinkUnusedWorkspaces() == [b.id, c.id])
        #expect(names() == ["a", "d", "b", "c"])

        store.setWorkspaceExpanded(b.id, expanded: true)
        store.setWorkspaceExpanded(b.id, expanded: false)
        #expect(store.sinkUnusedWorkspaces().isEmpty && names() == ["a", "d", "b", "c"])
        now += 3 * day
        #expect(store.sinkUnusedWorkspaces() == [d.id, b.id])
        #expect(names() == ["a", "c", "d", "b"])
    }
}
