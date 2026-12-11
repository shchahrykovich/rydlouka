import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class SidebarOpenLayoutTests: ChatTestCase {
    private typealias Section = WorkspaceSidebar.Coordinator.Section
    private var window: NSWindow!
    private var outline: RecordingOutlineView!
    private var coordinator: WorkspaceSidebar.Coordinator!
    private var layout: SidebarLayout = .open

    override func setUp() async throws {
        try await super.setUp()
        layout = GhosttyApp.shared.sidebarLayout
        GhosttyApp.shared.setSidebarLayout(.open)
        for workspace in store.namedWorkspaces where workspace.id != work { store.removeWorkspace(workspace.id) }
    }

    override func tearDown() async throws {
        GhosttyApp.shared.setSidebarLayout(layout)
        window?.orderOut(nil)
        (window, outline, coordinator) = (nil, nil, nil)
        try await super.tearDown()
    }

    func testEverySessionIsListedAboveTheProjects() throws {
        let inside = try session("Inside", in: docs), loose = try session("Loose")
        let other = store.addWorkspace(name: "other").id
        let last = try session("Last", to: other)
        buildSidebar()

        XCTAssertEqual(kinds, [.section, .session, .session, .session, .section, .workspace, .folder, .folder, .workspace])
        XCTAssertEqual([1, 2, 3].map { (outline.item(atRow: $0) as? SidebarNode)?.id }, [inside.id, loose.id, last.id])
        XCTAssertEqual([0, 4].map { cell(atRow: $0)?.textField?.stringValue }, ["Open", "Projects"])
        XCTAssertEqual(try info(inside.id), "work / docs")
        XCTAssertEqual(try info(loose.id), "work")
    }

    func testAnEmptyBlockHasNoHeader() {
        buildSidebar()
        XCTAssertEqual(kinds, [.section, .workspace, .folder, .folder])
        XCTAssertEqual(cell(atRow: 0)?.textField?.stringValue, "Projects")
    }

    func testAHeaderIsNeitherSelectedNorDraggedNorHasAMenu() throws {
        _ = try session("One")
        buildSidebar()
        let header = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertFalse(coordinator.outlineView(outline, shouldSelectItem: header))
        XCTAssertNil(coordinator.outlineView(outline, pasteboardWriterForItem: header))
        XCTAssertNil(coordinator.menu(forRow: 0))
    }

    func testTheSecondLineSaysThatASessionWaitsOrHasFinished() throws {
        let session = try session("Sync")
        buildSidebar()
        for (status, line) in [(AgentStatus.blocked, "work · waits for you"), (.completed, "work · finished"), (.active, "work"), (.idle, "work")] {
            store.setAgentIndicator(AgentIndicator(status: status), forSession: session.id)
            coordinator.reconcile()
            XCTAssertEqual(try info(session.id), line, "\(status)")
        }
    }

    func testTheShownSessionIsTheSelectedRowAndTheOrderStays() throws {
        let first = try session("First"), second = try session("Second")
        buildSidebar()
        store.selectSession(second.id)
        coordinator.reconcile()
        coordinator.syncSelection()
        XCTAssertEqual(outline.selectedRowIndexes, [try row(second.id)])
        XCTAssertEqual([1, 2].map { (outline.item(atRow: $0) as? SidebarNode)?.id }, [first.id, second.id])
    }

    func testAProjectWithOneFolderOfItsNameIsOneRowThatOpensTheFolder() throws {
        let (site, folder) = try project("site")
        buildSidebar()
        XCTAssertEqual(try node(site).children.count, 0)
        XCTAssertFalse(outline.isExpandable(try node(site)))
        coordinator.openPlace(try node(site))
        XCTAssertEqual(store.shownFolderID, folder.id)
        coordinator.syncSelection()
        XCTAssertEqual(outline.selectedRowIndexes, [try row(site)])

        let menu = try XCTUnwrap(coordinator.menu(forRow: try row(site)))
        XCTAssertTrue(Set(["Reveal in Finder", "Remove Folder", "New Session"]).isSubset(of: menu.items.map(\.title)))
        XCTAssertFalse(menu.items.contains { $0.title.hasSuffix(" Workspace") && ($0.title.hasPrefix("Collapse") || $0.title.hasPrefix("Expand")) })
        let new = try XCTUnwrap(menu.items.first { $0.title == "New Session" })
        coordinator.perform(new.action, with: new)
        XCTAssertEqual(store.selectedSessionID.flatMap { store.folder(ofSession: $0)?.id }, folder.id)
    }

    func testAProjectKeepsItsFolderRowsWhenItHasAChannelOrMoreFolders() throws {
        let (site, _) = try project("site")
        _ = try chats.create(nil, in: site)
        buildSidebar()
        XCTAssertEqual(try node(site).children.map(\.kind), [.channel, .folder])
        XCTAssertEqual(try node(work).children.map(\.kind), [.folder, .folder])
    }

    func testASessionIsReorderedOnlyInsideItsProjectAndFolder() throws {
        let first = try session("1"), second = try session("2"), third = try session("3")
        let other = store.addWorkspace(name: "other").id
        let foreign = try session("4", to: other)
        buildSidebar()

        XCTAssertTrue(try drop(third.id, atGap: 1))
        XCTAssertEqual(store.workspaces.first { $0.id == work }?.sessions.map(\.id), [third.id, first.id, second.id])
        XCTAssertEqual(outline.dropChildIndex, 1)
        XCTAssertFalse(try drop(third.id, atGap: 5), "a gap among the sessions of another project")
        XCTAssertFalse(try drop(foreign.id, atGap: 1))
        XCTAssertEqual(store.workspace(forSession: foreign.id)?.id, other)
    }

    func testASessionDroppedOnAProjectOrAFolderGoesThere() throws {
        let session = try session("One")
        let (site, folder) = try project("site")
        buildSidebar()
        XCTAssertTrue(try drop(session.id, on: docs.id))
        XCTAssertEqual(store.folder(ofSession: session.id)?.id, docs.id)
        coordinator.reconcile()
        XCTAssertTrue(try drop(session.id, on: site))
        XCTAssertEqual(store.workspace(forSession: session.id)?.id, site)
        XCTAssertEqual(store.folder(ofSession: session.id)?.id, folder.id)
    }

    func testTheNestedLayoutListsSessionsUnderTheirProjects() throws {
        let inside = try session("Inside", in: docs)
        buildSidebar()
        GhosttyApp.shared.setSidebarLayout(.nested)
        coordinator.reconcile()
        XCTAssertFalse(kinds.contains(.section))
        XCTAssertEqual(try node(docs.id).children.map(\.id), [inside.id])
        GhosttyApp.shared.setSidebarLayout(.open)
        coordinator.reconcile()
        XCTAssertEqual(kinds.first, .section)
    }

    func testAProjectsImageStandsBesideItsSessions() throws {
        let session = try session("One")
        buildSidebar()
        XCTAssertNil(coordinator.shownIcon(of: session))
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8"/></svg>"#
        let image = UUID().uuidString.lowercased() + ".svg"
        let directory = RowIconImages.shared.store.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(image)
        try svg.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(store.setIcon(.set(image, variants: Set(RowIconVariant.allCases)), forWorkspace: work))
        XCTAssertEqual(coordinator.shownIcon(of: session), image)
    }

    // MARK: - Helpers

    private var kinds: [SidebarNode.Kind] { (0 ..< outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? SidebarNode)?.kind } }

    private func session(_ name: String, in folder: WorkspaceFolder? = nil, to workspace: UUID? = nil) throws -> Session {
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace ?? work, cwd: "/tmp", select: false, folderID: folder?.id))
        store.renameSession(session.id, to: name)
        return session
    }

    private func project(_ name: String) throws -> (UUID, WorkspaceFolder) {
        let url = stateDir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let workspace = store.addWorkspace(name: name).id
        return (workspace, try store.addFolder(url.path, toWorkspace: workspace).get())
    }

    private func cell(atRow row: Int) -> SidebarCellView? { outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView }

    private func info(_ id: UUID) throws -> String? { (cell(atRow: try row(id)) as? SidebarInfoCellView)?.infoField.stringValue }

    private func node(_ id: UUID) throws -> SidebarNode { try XCTUnwrap(outline.item(atRow: try row(id)) as? SidebarNode) }

    private func row(_ id: UUID) throws -> Int {
        try XCTUnwrap((0 ..< outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.id == id }, "no row for \(id)")
    }

    private func drop(_ id: UUID, on target: UUID) throws -> Bool { try drop(id, item: try node(target), index: SidebarDrop.onItemIndex) }

    private func drop(_ id: UUID, atGap index: Int) throws -> Bool { try drop(id, item: nil, index: index) }

    private func drop(_ id: UUID, item: SidebarNode?, index: Int) throws -> Bool {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("agterm-open-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(id.uuidString, forType: sessionPasteboardType)
        let info = SidebarDrag(pasteboard, over: outline)
        guard coordinator.outlineView(outline, validateDrop: info, proposedItem: item, proposedChildIndex: index) == .move else { return false }
        return coordinator.outlineView(outline, acceptDrop: info, item: outline.dropItem, childIndex: outline.dropChildIndex)
    }

    private func buildSidebar() {
        outline = RecordingOutlineView()
        coordinator = WorkspaceSidebar.Coordinator(store: store, actions: actions)
        outline.dataSource = coordinator
        outline.delegate = coordinator
        outline.headerView = nil
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        scroll.documentView = outline
        window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        coordinator.outlineView = outline
        coordinator.renameController.outlineView = outline
        coordinator.seedExpansionFromModel()
        coordinator.rebuildAndReload()
    }
}
