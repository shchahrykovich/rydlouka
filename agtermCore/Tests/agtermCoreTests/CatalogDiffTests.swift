import Foundation
import Testing
@testable import agtermCore

struct CatalogDiffTests {
    @Test(arguments: CatalogFixture.transitions())
    func applyingTheChangesInOrderLandsOnTheNextCatalog(_ name: String, _ old: [CatalogWorkspace], _ new: [CatalogWorkspace]) {
        let current = CatalogFixture.snapshot(old)
        let next = CatalogFixture.snapshot(new)
        var applied = current

        for change in current.changes(to: next) { applied.apply(change) }

        #expect(applied.workspaces == next.workspaces, "\(name)")
    }

    @Test func anIconAloneIsAChangeOfItsRow() {
        let w = UUID()
        let image = UUID().uuidString.lowercased() + ".png"
        var session = CatalogFixture.session()
        var current = CatalogFixture.snapshot([CatalogWorkspace(id: w, name: "w", sessions: [session])])
        current.workspaces[0].icon = RowIcon()
        session.fields.icon = RowIcon(markedLight: image)
        var next = CatalogFixture.snapshot([CatalogWorkspace(id: w, name: "w", sessions: [session])])
        next.workspaces[0].icon = RowIcon(normalLight: image)
        var applied = current

        let changes = current.changes(to: next)
        for change in changes { applied.apply(change) }

        #expect(changes == [.workspaceChanged(id: w, name: "w", icon: RowIcon(normalLight: image)), .sessionChanged(session.fields)])
        #expect(applied.workspaces == next.workspaces)
    }
}
