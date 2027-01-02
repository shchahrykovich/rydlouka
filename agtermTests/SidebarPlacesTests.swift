import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class SidebarPlacesTests: ChatTestCase {
    private var window: NSWindow!
    private var outline: RecordingOutlineView!
    private var coordinator: WorkspaceSidebar.Coordinator!

    override func tearDown() async throws {
        window?.orderOut(nil)
        (window, outline, coordinator) = (nil, nil, nil)
        try await super.tearDown()
    }

    func testChannelsAndFoldersComeBeforeTheSessions() throws {
        let number = try channel()
        let loose = try session(), inside = try session(in: docs)
        buildSidebar()

        XCTAssertEqual(try node(work).children.map(\.kind), [.channel, .folder, .folder, .session])
        XCTAssertEqual(try node(work).children.last?.id, loose.id)
        XCTAssertEqual(try node(docs.id).children.map(\.id), [inside.id])

        coordinator.openPlace(try node(app.id))
        XCTAssertEqual(store.shownFolderID, app.id)
        XCTAssertEqual(coordinator.shownPlaceID, app.id)
        coordinator.openPlace(try node(try XCTUnwrap(chats.channel(number)).id))
        XCTAssertEqual(store.shownChat?.number, number)
    }

    func testOnlyWhatTheWindowShowsIsHighlighted() throws {
        let number = try channel()
        let shown = try session()
        store.selectSession(shown.id)
        buildSidebar()
        coordinator.syncSelection()
        XCTAssertEqual(outline.selectedRowIndexes, [try row(shown.id)])

        for view in WindowView.menuViews {
            store.setWindowView(view)
            coordinator.syncSelection()
            XCTAssertTrue(outline.selectedRowIndexes.isEmpty, "\(view) is highlighted in the menu")
        }
        XCTAssertEqual(store.selectedSessionID, shown.id)

        coordinator.openPlace(try node(try XCTUnwrap(chats.channel(number)).id))
        coordinator.syncSelection()
        XCTAssertEqual(outline.selectedRowIndexes, [try row(try XCTUnwrap(chats.channel(number)).id)])

        store.setWindowView(.usage)
        coordinator.syncSelection()
        outline.selectRowIndexes([try row(shown.id)], byExtendingSelection: false)
        XCTAssertEqual(store.windowView, .terminal, "a click on the same session returns to it")
    }

    func testTheFlaggedListHasNoChannelsAndFolders() throws {
        _ = try channel()
        let flagged = try session(in: docs)
        store.setFlag(true, forSession: flagged.id)
        store.setSidebarMode(.flagged)
        buildSidebar()
        let kinds = (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? SidebarNode)?.kind }
        XCTAssertFalse(kinds.contains(.channel) || kinds.contains(.folder))
        XCTAssertTrue(kinds.contains(.session))
    }

    func testTheFirstChannelIsMadeAtOnceAndTheNextOneIsNamed() throws {
        buildSidebar()
        coordinator.newChannel(in: work)
        XCTAssertEqual(chats.channels(of: work).map(\.name), ["general"])
        coordinator.reconcile()

        coordinator.newChannel(in: work)
        XCTAssertEqual(chats.channels(of: work).count, 1, "the second one waits for its name")
        let unnamed = try XCTUnwrap(coordinator.unnamedChannel)
        coordinator.nameChannel(unnamed.id, "Deploys")
        XCTAssertEqual(chats.channels(of: work).map(\.name), ["general", "deploys"])
        XCTAssertEqual(store.shownChat?.number, chats.channels(of: work).last?.number)
    }

    func testTheFolderMenuOpensASessionInItAndRemovesIt() throws {
        buildSidebar()
        let folder = try XCTUnwrap(coordinator.menu(forRow: try row(docs.id)))
        let new = try XCTUnwrap(folder.items.first)
        coordinator.perform(new.action, with: new)
        XCTAssertEqual(store.selectedSessionID.flatMap { store.folder(ofSession: $0)?.id }, docs.id)
        let remove = try XCTUnwrap(folder.items.last)
        coordinator.perform(remove.action, with: remove)
        XCTAssertNil(store.folder(withID: docs.id))
    }

    func testAWorkspaceRowOffersItsButtonsOnHoverAndTheFolderOneAddsAFolder() throws {
        buildSidebar()
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: try row(work), makeIfNecessary: true) as? SidebarCellView)
        func button(_ id: String) throws -> RowButtonStrip.Button { try XCTUnwrap(cell.rowButtons?.buttons.first { $0.button.id == id }) }
        XCTAssertEqual(cell.rowButtons?.isHidden, true)
        try enter(cell)
        cell.layoutSubtreeIfNeeded()
        XCTAssertEqual(cell.rowButtons?.isHidden, false)
        XCTAssertEqual(cell.rowButtons?.buttons.filter { $0.button.id != "claude" }.map(\.button.id), ["channel", "folder", "terminal"])
        let folder = try button("folder")

        let news = stateDir.appendingPathComponent("news").path
        try FileManager.default.createDirectory(atPath: news, withIntermediateDirectories: true)
        coordinator.chooseFolder = { _ in nil }
        folder.performClick(nil)
        XCTAssertEqual(store.workspaces.first { $0.id == work }?.folders.count, 2)
        XCTAssertEqual(cell.rowButtons?.isHidden, true, "the panel took the mouse")
        coordinator.chooseFolder = { _ in news }
        coordinator.rowButtonClicked(folder)
        XCTAssertEqual(store.workspaces.first { $0.id == work }?.folders.map(\.name), ["app", "docs", "news"])
        XCTAssertEqual(store.shownFolderID.flatMap { store.folder(withID: $0)?.folder.path }, news)
        XCTAssertNil(window.attachedSheet)

        coordinator.rowButtonClicked(folder)
        XCTAssertEqual(store.workspaces.first { $0.id == work }?.folders.count, 3)
        window.endSheet(try XCTUnwrap(window.attachedSheet, "nothing says that the folder is already there"))
    }

    func testTheHoverButtonsStayOnlyOnTheRowUnderThePointer() throws {
        let other = store.addWorkspace(name: "other").id
        buildSidebar()
        let first = try cell(work), second = try cell(other)
        first.updateTrackingAreas()
        try enter(first)
        XCTAssertEqual(first.rowButtons?.isHidden, false)
        let area = first.trackingAreas
        first.updateTrackingAreas()
        XCTAssertEqual(first.trackingAreas, area, "a new area forgets that the pointer is inside and reports no exit")
        try enter(second)
        XCTAssertEqual(first.rowButtons?.isHidden, true)
        XCTAssertEqual(second.rowButtons?.isHidden, false)
    }

    func testARowShowsItsOwnButtonsAndOneOpensASessionInTheFolder() throws {
        let edit = RowButtonEdit(action: .session("make test"), label: "Run tests")
        try store.changeRowButtons(of: .folder(docs.id), .add("tests", edit, at: .first)).get()
        buildSidebar()
        let cell = try cell(docs.id), other = try self.cell(app.id)
        try enter(other)
        XCTAssertEqual(other.rowButtons?.buttons.contains { $0.button.id == "tests" }, false)
        try enter(cell)
        try XCTUnwrap(cell.rowButtons?.buttons.first).performClick(nil)
        let opened = expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { self.store.selectedSessionID != nil } }, evaluatedWith: nil)
        wait(for: [opened], timeout: 5)
        let session = try XCTUnwrap(store.selectedSessionID.flatMap(store.session(withID:)))
        XCTAssertEqual(store.folder(ofSession: session.id)?.id, docs.id)
        XCTAssertEqual(session.displayName, "Run tests")
    }

    /// Such a folder has no row of its own, so a set kept on it would never show.
    func testTheButtonsOfAFolderThatSharesTheRowOfItsWorkspaceAreTheWorkspacesOnes() throws {
        let shared = store.addWorkspace(name: "news").id
        let news = stateDir.appendingPathComponent("news")
        try FileManager.default.createDirectory(at: news, withIntermediateDirectories: true)
        let folder = try store.addFolder(news.path, toWorkspace: shared).get()
        XCTAssertEqual(actions.rowButtonOwner(ofFolder: folder.id, in: store), .workspace(shared))
        XCTAssertEqual(actions.rowButtonOwner(ofFolder: docs.id, in: store), .folder(docs.id))
    }

    func testAFolderShowsItsFullPathOnHoverAlsoWhenItsNameIsCut() throws {
        let long = stateDir.appendingPathComponent(String(repeating: "long", count: 30))
        try FileManager.default.createDirectory(at: long, withIntermediateDirectories: true)
        let cut = try store.addFolder(long.path, toWorkspace: work).get()
        buildSidebar()
        for folder in [docs!, cut] {
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: try row(folder.id), makeIfNecessary: true) as? SidebarCellView)
            cell.layoutSubtreeIfNeeded()
            XCTAssertEqual([cell.toolTip, cell.textField?.toolTip, cell.imageView?.toolTip], [folder.path, folder.path, folder.path])
        }
    }

    func testAFoldedFolderShowsThatASessionInItWaits() throws {
        let inside = try session(in: docs)
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: inside.id)
        buildSidebar()
        outline.expandItem(try node(docs.id))
        XCTAssertTrue(coordinator.foldedAttention(forFolder: docs.id).isEmpty)
        outline.collapseItem(try node(docs.id))
        XCTAssertEqual(coordinator.foldedAttention(forFolder: docs.id).map(\.indicator.status), [.blocked])
    }

    func testAFoldedWorkspaceShowsTheUnreadMessagesOfItsChannels() throws {
        let number = try channel(), loose = try session()
        buildSidebar()
        outline.collapseItem(try node(work))
        try chats.post("Done", to: number, author: .assistant, name: "Rydlouka")
        coordinator.reconcile()
        XCTAssertEqual(try badge(work).count, 1)
        XCTAssertEqual(try badge(work).color, MarkColor.messages)
        XCTAssertFalse(try badge(work).isHidden)

        loose.unseenCount = 2
        coordinator.reconcile()
        XCTAssertEqual(try badge(work).count, 3)
        XCTAssertEqual(try badge(work).color, MarkColor.notifications)

        loose.unseenCount = 0
        try chats.open(number)
        coordinator.reconcile()
        XCTAssertTrue(try badge(work).isHidden)
    }

    func testAWorkspaceWithSeveralFoldersOpensItsOwnFolder() throws {
        buildSidebar()
        coordinator.openPlace(try node(work))
        XCTAssertNil(store.shownFolderID, "it has no folder of its own yet")

        let own = stateDir.appendingPathComponent("own").path
        try FileManager.default.createDirectory(atPath: own, withIntermediateDirectories: true)
        _ = try store.setDirectory(own, ofWorkspace: work).get()
        coordinator.openPlace(try node(work))
        XCTAssertEqual(store.shownFolderID, work)
        XCTAssertEqual(store.shownFolderPage?.filesRoot, own)
        coordinator.syncSelection()
        XCTAssertEqual(outline.selectedRowIndexes, [try row(work)])

        _ = try store.setDirectory(app.path, ofWorkspace: work).get()
        actions.followWorkspaceDirectory(in: store)
        XCTAssertEqual(store.shownFolderPage?.filesRoot, app.path)
        store.removeFolder(docs.id)
        XCTAssertFalse(coordinator.showsOwnFolder(ofRow: try node(work)), "one folder left: the row folds as before")
    }

    func testAProjectWithOneFolderOfItsNameIsOneRowWithTheSessionsInIt() throws {
        let (site, folder) = try project("site")
        buildSidebar()
        XCTAssertFalse(try XCTUnwrap(coordinator.menu(forRow: try row(site))).items.contains { $0.title == "Collapse Workspace" })
        coordinator.openPlace(try node(site))
        XCTAssertEqual(store.shownFolderID, folder.id)
        coordinator.syncSelection()
        XCTAssertEqual(outline.selectedRowIndexes, [try row(site)])

        let menu = try XCTUnwrap(coordinator.menu(forRow: try row(site)))
        XCTAssertTrue(Set(["Reveal in Finder", "Remove Folder"]).isSubset(of: menu.items.map(\.title)))
        let new = try XCTUnwrap(menu.items.first { $0.title == "New Session" })
        coordinator.perform(new.action, with: new)
        coordinator.reconcile()
        coordinator.syncSelection()
        let inside = try XCTUnwrap(store.selectedSessionID)
        XCTAssertEqual(store.folder(ofSession: inside)?.id, folder.id)
        XCTAssertEqual(try node(site).children.map(\.id), [inside])
        XCTAssertEqual(outline.selectedRowIndexes, [try row(inside)])

        _ = try chats.create(nil, in: site)
        coordinator.reconcile()
        XCTAssertEqual(try node(site).children.map(\.kind), [.channel, .folder], "a channel needs the folder's own row")
    }

    func testAProjectThatStandsForItsFolderTakesSessionsIntoIt() throws {
        let (site, folder) = try project("site")
        let first = try XCTUnwrap(store.addSession(toWorkspace: site, cwd: "/tmp", select: false, folderID: folder.id))
        let second = try session(), third = try session()
        buildSidebar()
        XCTAssertTrue(try drop(second.id, onto: site))
        XCTAssertEqual(sessions(in: folder), [first.id, second.id])
        coordinator.rebuildAndReload()
        XCTAssertTrue(try drop(third.id, onto: site, childIndex: 1))
        XCTAssertEqual(sessions(in: folder), [first.id, third.id, second.id])
        coordinator.rebuildAndReload()
        XCTAssertTrue(try drop(second.id, onto: site, childIndex: 1))
        XCTAssertEqual(sessions(in: folder), [first.id, second.id, third.id])
    }

    func testAFoldedWorkspaceShowsThatASessionInItWaits() throws {
        let inside = try session(in: docs), other = try session()
        store.setAgentIndicator(AgentIndicator(status: .active), forSession: other.id)
        buildSidebar()
        XCTAssertEqual(try cell(work).statusIcon.status, .idle)
        outline.collapseItem(try node(work))
        XCTAssertEqual(try cell(work).statusIcon.status, .active)
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: inside.id)
        coordinator.reconcile()
        XCTAssertEqual(try cell(work).statusIcon.status, .blocked)
        outline.expandItem(try node(work))
        XCTAssertEqual(try cell(work).statusIcon.status, .idle)
    }

    func testAProjectOrFolderWithSessionsIsAsBrightAsTheTheme() throws {
        buildSidebar()
        func strength(_ id: UUID) throws -> CGFloat { try XCTUnwrap(try cell(id).textField?.textColor).alphaComponent }
        XCTAssertLessThan(try strength(work), 1)
        let inside = try session(in: docs)
        coordinator.reconcile()
        XCTAssertEqual(try strength(work), 1)
        XCTAssertEqual(try strength(docs.id), 1)
        XCTAssertLessThan(try strength(app.id), 1)
        outline.collapseItem(try node(work))
        XCTAssertEqual(try strength(work), 1)
        outline.expandItem(try node(work))
        outline.expandItem(try node(docs.id))
        XCTAssertLessThan(try strength(inside.id), 1)
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: inside.id)
        coordinator.reconcile()
        XCTAssertEqual(try strength(inside.id), 1)
        _ = store.closeSession(inside.id)
        coordinator.reconcile()
        XCTAssertLessThan(try strength(work), 1)
        XCTAssertLessThan(try strength(docs.id), 1)
    }

    func testAnOpenProjectWithoutSessionsFoldsAfterFiveQuietMinutes() throws {
        let withSession = store.addWorkspace(name: "busy").id, unread = store.addWorkspace(name: "unread").id
        let shown = store.addWorkspace(name: "shown").id
        for id in [withSession, unread, shown] { _ = try store.addFolder(docs.path, toWorkspace: id).get() }
        _ = store.addSession(toWorkspace: withSession, cwd: "/tmp")
        let number = try chats.create(nil, in: unread).number
        try chats.post("Done", to: number, author: .assistant, name: "Rydlouka")
        let folder = try XCTUnwrap(store.workspaces.first { $0.id == shown }?.folders.first)
        store.showFolder(folder.id)
        buildSidebar()
        var pointerOver = false
        coordinator.pointerIsOverSidebar = { pointerOver }
        func open(_ id: UUID) throws -> Bool { outline.isItemExpanded(try node(id)) }
        let start = Date()
        func minutes(_ count: Double) { coordinator.foldInactiveWorkspaces(now: start.addingTimeInterval(count * 60)) }

        minutes(0)
        minutes(4.9)
        XCTAssertTrue(try open(work))
        pointerOver = true
        minutes(5)
        XCTAssertTrue(try open(work), "nothing moves under the pointer")
        pointerOver = false
        minutes(5)
        XCTAssertFalse(try open(work))
        XCTAssertEqual(store.workspaces.first { $0.id == work }?.isExpanded, false)
        for id in [withSession, unread, shown] { XCTAssertTrue(try open(id)) }

        outline.expandItem(try node(work))
        minutes(6)
        XCTAssertTrue(try open(work), "opening it starts the time again")
        store.showFolder(docs.id)
        minutes(10)
        XCTAssertTrue(try open(work))
        store.setWindowView(.terminal)
        minutes(11)
        minutes(15.9)
        XCTAssertTrue(try open(work), "a visit starts the time again")
        minutes(16)
        XCTAssertFalse(try open(work))
    }

    func testDropsMoveASessionInsideItsFolderAndOutOfIt() throws {
        _ = try channel()
        let first = try session(in: docs), second = try session(in: docs)
        buildSidebar()

        XCTAssertTrue(try drop(second.id, onto: docs.id, childIndex: 0))
        XCTAssertEqual(sessions(in: docs), [second.id, first.id])

        coordinator.rebuildAndReload()
        XCTAssertTrue(try drop(first.id, onto: work, childIndex: 0))
        XCTAssertNil(store.folder(ofSession: first.id))
        XCTAssertEqual(store.workspace(forSession: first.id)?.id, work)
    }

    func testAFolderTakesASessionDroppedOnItOrBetweenItsSessions() throws {
        _ = try channel()
        let first = try session(in: docs), loose = try session(), other = try session(in: app)
        let companion = try store.addCompanion(to: loose.id).get()
        let elsewhere = try XCTUnwrap(store.addSession(toWorkspace: store.addWorkspace(name: "other").id, cwd: "/tmp", select: false))
        buildSidebar()

        XCTAssertFalse(try drop(companion.id, onto: docs.id), "a companion stays with its session")
        XCTAssertTrue(try drop(loose.id, onto: docs.id))
        XCTAssertEqual((outline.dropItem as? SidebarNode)?.id, docs.id)
        XCTAssertEqual(outline.dropChildIndex, SidebarDrop.onItemIndex)
        XCTAssertEqual(sessions(in: docs), [first.id, loose.id])
        XCTAssertEqual(store.companions(of: loose.id).map(\.id), [companion.id])
        XCTAssertEqual(loose.initialCwd, "/tmp", "it works where it did")

        coordinator.rebuildAndReload()
        XCTAssertTrue(try drop(other.id, onto: docs.id, childIndex: 1))
        XCTAssertEqual(sessions(in: docs), [first.id, other.id, loose.id])
        coordinator.rebuildAndReload()
        XCTAssertTrue(try drop(elsewhere.id, onto: docs.id, childIndex: 0))
        XCTAssertEqual(sessions(in: docs), [elsewhere.id, first.id, other.id, loose.id])
        coordinator.rebuildAndReload()
        XCTAssertTrue(try drop(elsewhere.id, onto: app.id, childIndex: 0), "an empty folder")
        XCTAssertEqual(sessions(in: app), [elsewhere.id])
        coordinator.rebuildAndReload()
        XCTAssertEqual(try node(docs.id).children.map(\.id), [first.id, other.id, loose.id])
    }

    func testCompanionsDroppedBetweenSessionsLandThereInAWorkspaceWithFolders() throws {
        _ = try session(in: docs)
        let parent = try session(), last = try session()
        let pair = try (0..<2).map { _ in try store.addCompanion(to: parent.id).get().id }
        buildSidebar()
        XCTAssertTrue(try drop(pair, onto: work, childIndex: 3))
        coordinator.rebuildAndReload()
        XCTAssertEqual(try node(work).children.map(\.id), [app.id, docs.id, parent.id] + pair + [last.id])
    }

    func testCompanionsDroppedInAProjectThatStandsForItsFolderLandWhereDropped() throws {
        for count in [1, 2] {
            let (site, folder) = try project("site\(count)")
            let rows = try (0..<2).map { _ in
                try XCTUnwrap(store.addSession(toWorkspace: site, cwd: "/tmp", select: false, folderID: folder.id)).id
            }
            let dragged = try (0..<count).map { _ in try store.addCompanion(to: rows[0]).get().id }
            buildSidebar()
            XCTAssertTrue(try drop(dragged, onto: site, childIndex: 1))
            coordinator.rebuildAndReload()
            XCTAssertEqual(try node(site).children.map(\.id), [rows[0]] + dragged + [rows[1]], "\(count) dragged")
        }
    }

    func testSeveralSessionsMoveIntoAFolderTogether() throws {
        let inside = try session(in: docs), last = try session(in: docs), first = try session(), second = try session()
        buildSidebar()
        XCTAssertTrue(try drop([first.id, second.id], onto: docs.id, childIndex: 1))
        XCTAssertEqual(sessions(in: docs), [inside.id, first.id, second.id, last.id])
    }

    func testTheOpenSessionStaysInViewWhenAFoldedFolderTakesIt() throws {
        _ = try session(in: docs)
        let loose = try session()
        store.selectSession(loose.id)
        buildSidebar()
        coordinator.syncSelection()
        outline.collapseItem(try node(docs.id))
        XCTAssertTrue(try drop(loose.id, onto: docs.id))
        coordinator.reconcile()
        coordinator.syncSelection()
        XCTAssertEqual(outline.selectedRowIndexes, [try row(loose.id)])
    }

    func testMoveToOffersTheFoldersOfEveryWorkspace() throws {
        let other = store.addWorkspace(name: "other").id
        let there = try store.addFolder(app.path, toWorkspace: other).get()
        let loose = try session(), inside = try session(in: docs)
        buildSidebar()

        func menu(_ id: UUID) throws -> [NSMenuItem] {
            let items = try XCTUnwrap(coordinator.menu(forRow: try row(id))?.items.first { $0.title == "Move to" }?.submenu?.items)
            return items.filter { $0.title != ControlWorkspaceNode.rootLabel }
        }
        func shown(_ items: [NSMenuItem]) -> [String] {
            items.map { String(repeating: "  ", count: $0.indentationLevel) + $0.title + ($0.isEnabled ? "" : " (off)") }
        }
        XCTAssertEqual(shown(try menu(loose.id)).suffix(5), ["work (off)", "  app", "  docs", "other", "  app"])
        XCTAssertEqual(shown(try menu(inside.id)).suffix(5), ["work", "  app", "  docs (off)", "other", "  app"])

        let toOther = try XCTUnwrap(try menu(loose.id).last)
        coordinator.perform(toOther.action, with: toOther)
        XCTAssertEqual(store.folder(ofSession: loose.id)?.id, there.id)
        let out = try XCTUnwrap(try menu(inside.id).first { $0.title == "work" })
        coordinator.perform(out.action, with: out)
        XCTAssertNil(store.folder(ofSession: inside.id))
        XCTAssertEqual(store.workspace(forSession: inside.id)?.id, work)
    }

    private func sessions(in folder: WorkspaceFolder) -> [UUID] {
        store.folder(withID: folder.id)?.workspace.sessions(inFolder: folder.id).map(\.id) ?? []
    }

    func testAFolderIsDraggedToAnotherPlaceAmongTheFolders() throws {
        _ = try channel()
        let news = stateDir.appendingPathComponent("news")
        try FileManager.default.createDirectory(at: news, withIntermediateDirectories: true)
        let last = try store.addFolder(news.path, toWorkspace: work).get()
        let inside = try session(in: docs)
        buildSidebar()
        outline.expandItem(try node(docs.id))
        var order: [UUID] { store.workspaces.first { $0.id == work }?.folders.map(\.id) ?? [] }

        XCTAssertTrue(try dropFolder(app.id, below: docs.id))
        XCTAssertEqual(outline.dropChildIndex, 3, "after the channel and two folders")
        XCTAssertEqual(order, [docs.id, app.id, last.id])
        XCTAssertEqual(store.folder(ofSession: inside.id)?.id, docs.id)

        coordinator.rebuildAndReload()
        XCTAssertTrue(try dropFolder(app.id, below: last.id))
        XCTAssertEqual(order, [docs.id, last.id, app.id])

        coordinator.rebuildAndReload()
        XCTAssertTrue(try dropFolder(app.id, below: work), "the top of the workspace")
        XCTAssertEqual(order, [app.id, docs.id, last.id])

        coordinator.rebuildAndReload()
        XCTAssertFalse(try dropFolder(app.id, below: app.id), "it is there already")
        XCTAssertEqual(order, [app.id, docs.id, last.id])
    }

    func testAFolderDroppedOnAnotherWorkspaceIsAddedThereAndStays() throws {
        let inside = try session(in: docs)
        let other = store.addWorkspace(name: "other").id
        let there = try XCTUnwrap(store.addSession(toWorkspace: other, cwd: "/tmp", select: false))
        store.ensureRoot()
        let root = try XCTUnwrap(store.workspaces.first(where: \.isRoot)).id
        let top = try XCTUnwrap(store.addSession(toWorkspace: root, cwd: "/tmp", select: false))
        buildSidebar()
        func folders(_ id: UUID) -> [WorkspaceFolder] { store.workspaces.first { $0.id == id }?.folders ?? [] }

        XCTAssertTrue(try dropFolder(docs.id, below: other, as: .copy))
        XCTAssertEqual(outline.dropChildIndex, SidebarDrop.onItemIndex)
        coordinator.rebuildAndReload()
        XCTAssertTrue(try dropFolder(app.id, below: there.id, as: .copy), "any row of the workspace takes it")
        XCTAssertEqual((outline.dropItem as? SidebarNode)?.id, other, "the workspace is highlighted, not the session")
        XCTAssertEqual(folders(other).map(\.path), [docs.path, app.path])
        XCTAssertEqual(folders(work).map(\.id), [app.id, docs.id])
        XCTAssertEqual(store.folder(ofSession: inside.id)?.id, docs.id)

        coordinator.rebuildAndReload()
        XCTAssertFalse(try dropFolder(docs.id, below: other, as: .copy), "it is there already")
        XCTAssertFalse(try dropFolder(docs.id, below: top.id, as: .copy), "the top level has no folders")
        XCTAssertEqual(folders(other).count, 2)
    }

    private func dropFolder(_ id: UUID, below target: UUID, as operation: NSDragOperation = .move) throws -> Bool {
        let source = try XCTUnwrap(coordinator.outlineView(outline, pasteboardWriterForItem: try node(id)) as? NSPasteboardItem)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("agterm-folder-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([source])
        let rect = outline.rect(ofRow: try row(target))
        let info = SidebarDrag(pasteboard, over: outline, at: outline.convert(NSPoint(x: rect.midX, y: rect.maxY - 2), to: nil))
        let answer = coordinator.outlineView(outline, validateDrop: info, proposedItem: try node(target), proposedChildIndex: SidebarDrop.onItemIndex)
        guard answer == operation else {
            XCTAssertEqual(answer, [])
            return false
        }
        return coordinator.outlineView(outline, acceptDrop: info, item: outline.dropItem, childIndex: outline.dropChildIndex)
    }

    private func enter(_ cell: SidebarCellView) throws {
        cell.mouseEntered(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                                     trackingNumber: 0, userData: nil)))
    }

    private func cell(_ id: UUID) throws -> SidebarCellView {
        try XCTUnwrap(outline.view(atColumn: 0, row: try row(id), makeIfNecessary: true) as? SidebarCellView)
    }

    private func project(_ name: String) throws -> (UUID, WorkspaceFolder) {
        let url = stateDir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let workspace = store.addWorkspace(name: name).id
        return (workspace, try store.addFolder(url.path, toWorkspace: workspace).get())
    }

    private func session(in folder: WorkspaceFolder? = nil) throws -> Session {
        try XCTUnwrap(store.addSession(toWorkspace: work, cwd: "/tmp", select: false, folderID: folder?.id))
    }

    private func drop(_ id: UUID, onto target: UUID, childIndex: Int = SidebarDrop.onItemIndex) throws -> Bool {
        try drop([id], onto: target, childIndex: childIndex)
    }

    private func drop(_ ids: [UUID], onto target: UUID, childIndex: Int = SidebarDrop.onItemIndex) throws -> Bool {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("agterm-places-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(ids.map(\.uuidString).joined(separator: "\n"), forType: sessionPasteboardType)
        let info = SidebarDrag(pasteboard, over: outline)
        guard coordinator.outlineView(outline, validateDrop: info, proposedItem: try node(target), proposedChildIndex: childIndex) == .move
        else { return false }
        return coordinator.outlineView(outline, acceptDrop: info, item: outline.dropItem, childIndex: outline.dropChildIndex)
    }

    private func badge(_ id: UUID) throws -> BadgeView {
        try XCTUnwrap(outline.view(atColumn: 0, row: try row(id), makeIfNecessary: true) as? SidebarCellView).badge
    }

    private func node(_ id: UUID) throws -> SidebarNode { try XCTUnwrap(outline.item(atRow: try row(id)) as? SidebarNode) }

    private func row(_ id: UUID) throws -> Int {
        try XCTUnwrap((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.id == id }, "no row for \(id)")
    }

    private func buildSidebar() {
        outline = RecordingOutlineView()
        coordinator = WorkspaceSidebar.Coordinator(store: store, actions: actions)
        coordinator.foldBack.mouseButtonsDown = { false }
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
