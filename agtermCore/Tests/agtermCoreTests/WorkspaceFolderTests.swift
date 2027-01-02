import Foundation
import Testing
@testable import agtermCore

@MainActor
struct WorkspaceFolderTests {
    private let store = makeStore()
    private let work: Workspace
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID().uuidString)").resolvingSymlinksInPath()
        for name in ["app", "slide shows", "other/app"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        store.addWorkspace(name: "other")
        work = store.addWorkspace(name: "work")
        store.ensureRoot()
    }

    private func add(_ name: String) throws -> WorkspaceFolder {
        try store.addFolder(root.appendingPathComponent(name).path, toWorkspace: work.id).get()
    }

    private func session(in folder: WorkspaceFolder? = nil) throws -> Session {
        try #require(store.addSession(toWorkspace: work.id, cwd: "/tmp", folderID: folder?.id))
    }

    private var current: Workspace { store.workspaces.first { $0.id == work.id } ?? work }

    @Test func aFolderIsNamedAsOneWordAndNeverTwiceTheSame() throws {
        #expect(try add("app").name == "app")
        #expect(try add("slide shows").name == "slide-shows")
        #expect(try add("other/app").name == "app-2")
        #expect(try add("app").name == "app")
        #expect(current.folders.map(\.name) == ["app", "slide-shows", "app-2"])
        #expect(WorkspaceFolder.name(forPath: "/work/rydlouka", taken: []) == "rydlouka-2", "@rydlouka is the assistant of the chats")
    }

    @Test func theSameFolderCanBeInSeveralWorkspaces() throws {
        let other = try #require(store.workspaces.first { $0.name == "other" })
        let here = try add("app")
        let there = try store.addFolder(here.path, toWorkspace: other.id).get()
        #expect(there.path == here.path && there.name == "app" && there.id != here.id)
        let inside = try session(in: here)
        #expect(store.removeFolder(there.id))
        #expect(store.folder(withID: here.id) != nil)
        #expect(store.folder(ofSession: inside.id)?.id == here.id)
    }

    @Test func aFolderMovesAmongTheFoldersOfItsWorkspace() throws {
        let app = try add("app"), slides = try add("slide shows"), last = try add("other/app")
        store.reorderFolder(last.id, .up)
        #expect(current.folders.map(\.id) == [app.id, last.id, slides.id])
        store.reorderFolder(app.id, .bottom)
        #expect(current.folders.map(\.id) == [last.id, slides.id, app.id])
        store.reorderFolder(last.id, .up)
        #expect(current.folders.map(\.id) == [last.id, slides.id, app.id], "it is the first one already")
        store.moveFolder(app.id, at: -5)
        #expect(current.folders.map(\.id) == [app.id, last.id, slides.id])
        store.moveFolder(app.id, at: 99)
        #expect(current.folders.map(\.id) == [last.id, slides.id, app.id])
        store.moveFolder(UUID(), at: 0)
        #expect(current.folders.map(\.id) == [last.id, slides.id, app.id])
    }

    @Test func aFolderIsRefusedWhereItCannotWork() throws {
        let missing = root.appendingPathComponent("gone").path
        #expect(store.addFolder(missing, toWorkspace: work.id) == .failure(.noSuchDirectory(missing)))
        #expect(store.addFolder(root.path, toWorkspace: UUID()) == .failure(.noSuchWorkspace))
        #expect(store.addFolder(root.path, toWorkspace: try #require(store.rootWorkspace).id) == .failure(.topLevel))
        try Data().write(to: root.appendingPathComponent("file"))
        let file = root.appendingPathComponent("file").path
        #expect(store.addFolder(file, toWorkspace: work.id) == .failure(.noSuchDirectory(file)))
        let server = makeHeadlessSession(split: false).store
        #expect(server.addFolder(root.path, toWorkspace: server.workspaces[0].id) == .failure(.remote))
    }

    @Test func sessionsOfFoldersComeBeforeTheOthers() throws {
        let loose = try session()
        let app = try add("app"), shows = try add("slide shows")
        let inShows = try session(in: shows), inApp = try session(in: app)
        let companion = try store.addCompanion(to: inShows.id, options: CompanionOptions(cwd: "/tmp")).get()
        #expect(current.sessionsInRowOrder.map(\.id) == [inApp, inShows, companion, loose].map(\.id))
        #expect(store.navigableSessions.map(\.id) == [inApp, inShows, companion, loose].map(\.id))
        #expect(current.looseSessions.map(\.id) == [loose.id])
        #expect(store.folder(ofSession: companion.id) == shows)
        #expect(store.folder(ofSession: loose.id) == nil)
    }

    @Test func aCompanionPromotedWithoutAPlaceStaysInTheFolderAfterItsParent() throws {
        let app = try add("app"), docs = try add("slide shows")
        let first = try session(in: app), last = try session(in: app), other = try session(in: docs)
        _ = try session()
        let ofFirst = try store.addCompanion(to: first.id, options: CompanionOptions(cwd: "/tmp")).get()
        let ofLast = try store.addCompanion(to: last.id, options: CompanionOptions(cwd: "/tmp")).get()
        try store.promoteCompanion(ofFirst.id, to: .afterOwnGroup).get()
        try store.promoteCompanion(ofLast.id, to: .afterOwnGroup).get()
        #expect(current.sessions(inFolder: app.id).map(\.id) == [first, ofFirst, last, ofLast].map(\.id))
        #expect(current.sessions(inFolder: docs.id).map(\.id) == [other.id])
    }

    @Test func removingAFolderKeepsItsSessionsAndFiles() throws {
        let app = try add("app")
        let inside = try session(in: app)
        store.showFolder(app.id)
        #expect(store.removeFolder(app.id))
        #expect(!store.removeFolder(app.id))
        #expect(current.folders.isEmpty)
        #expect(current.looseSessions.map(\.id) == [inside.id])
        #expect(store.windowView == .terminal && store.shownFolderID == nil)
        #expect(FileManager.default.fileExists(atPath: app.path))
    }

    @Test func aSavedWorkspaceHasItsFoldersBack() throws {
        let app = try add("app")
        let inside = try session(in: app), loose = try session()
        store.setFolderExpanded(app.id, expanded: false)
        let data = try JSONEncoder().encode(store.snapshot())
        let restored = makeStore()
        restored.restore(from: try JSONDecoder().decode(Snapshot.self, from: data))
        let workspace = try #require(restored.workspaces.first { $0.id == work.id })
        #expect(workspace.folders.map(\.id) == [app.id])
        #expect(workspace.folders.first?.isExpanded == false)
        #expect(workspace.sessions(inFolder: app.id).map(\.id) == [inside.id])
        #expect(workspace.looseSessions.map(\.id) == [loose.id])
    }

    @Test func aWorkspaceWithoutFoldersIsSavedAsBefore() throws {
        _ = try session()
        let text = String(decoding: try JSONEncoder().encode(store.snapshot()), as: UTF8.self)
        #expect(!text.contains("folder"))
    }

    @Test func aFolderIsFoundByNameAndSaysWhenTheNameIsNotEnough() throws {
        let app = try add("app")
        #expect(store.resolveFolder("@APP") == .success(app.id))
        #expect(store.resolveFolder(app.id.uuidString) == .success(app.id))
        #expect(store.resolveFolder("nope") == .failure(.noSuchFolder("nope")))
        let other = try #require(store.workspaces.first { $0.name == "other" })
        let same = try store.addFolder(app.path, toWorkspace: other.id).get()
        #expect(store.resolveFolder("app") == .failure(.ambiguous("app")))
        #expect(store.resolveFolder("app", workspace: other.id) == .success(same.id))
    }

    @Test func movingASessionOutOfItsWorkspaceTakesItOutOfTheFolder() throws {
        let app = try add("app")
        let inside = try session(in: app)
        let other = try #require(store.workspaces.first { $0.name == "other" })
        store.moveSession(inside.id, toWorkspace: other.id)
        #expect(inside.folderID == nil)
        #expect(store.workspace(forSession: inside.id)?.id == other.id)
    }

    @Test func aSessionTakenOutOfItsFolderStaysOpenInTheWorkspace() throws {
        let app = try add("app")
        let inside = try session(in: app), other = try session()
        store.takeOutOfFolder([inside.id, other.id, UUID()])
        #expect(store.folder(ofSession: inside.id) == nil)
        #expect(current.sessions(inFolder: app.id).isEmpty)
        #expect(Set(current.sessions.map(\.id)) == [inside.id, other.id])
    }

    @Test func aFolderFoldsBackOnlyAfterARevealAndAFoldedOneIsSteppedOver() throws {
        let app = try add("app"), shows = try add("slide shows")
        let inside = try session(in: app), hidden = try session(in: shows), loose = try session()
        store.setFolderExpanded(shows.id, expanded: false)
        store.noteSidebarExpansion([work.id])
        store.noteSidebarParentExpansion([app.id])
        store.selectSession(loose.id)
        #expect(store.leftRevealedGroupIDs.isEmpty, "the user left it open")

        store.noteSidebarParentExpansion([app.id, shows.id])
        store.selectSession(try store.addCompanion(to: hidden.id).get().id)
        #expect(store.leftRevealedGroupIDs.isEmpty, "it holds the selection")
        store.selectSession(loose.id)
        #expect(store.leftRevealedGroupIDs == [shows.id])

        store.noteSidebarParentExpansion([app.id])
        store.selectSession(inside.id)
        store.navigateSession(.nextVisible)
        #expect(store.selectedSessionID == loose.id)
    }

    @Test func aFolderTakesSessionsFromAnywhereWithTheirCompanions() throws {
        let app = try add("app")
        let first = try session(in: app), loose = try session()
        let companion = try store.addCompanion(to: loose.id).get()
        let other = try #require(store.workspaces.first { $0.name == "other" })
        let elsewhere = try #require(store.addSession(toWorkspace: other.id, cwd: "/usr"))

        #expect(!store.moveSessions([companion.id], toFolder: app.id), "its parent stays")
        #expect(!store.moveSessions([loose.id, UUID()], toFolder: app.id))
        #expect(!store.moveSessions([loose.id], toFolder: UUID()))
        #expect(loose.folderID == nil)
        #expect(store.moveSessions([loose.id, companion.id, elsewhere.id], toFolder: app.id))
        #expect(current.sessions(inFolder: app.id).map(\.id) == [first.id, elsewhere.id, loose.id], "in the order of the sidebar")
        #expect(store.companions(of: loose.id).map(\.id) == [companion.id])
        #expect(companion.folderID == nil && elsewhere.initialCwd == "/usr")
    }

    @Test func aMoveToTheWorkspaceItselfTakesSessionsOutOfTheirFolder() throws {
        let app = try add("app")
        let inside = try session(in: app), second = try session(in: app), loose = try session()
        #expect(store.moveSessions([inside.id], outOfFoldersTo: work.id) == 1)
        #expect(current.looseSessions.map(\.id) == [loose.id, inside.id])
        let other = try #require(store.workspaces.first { $0.name == "other" })
        let elsewhere = try #require(store.addSession(toWorkspace: other.id, cwd: "/tmp"))
        #expect(store.moveSessions([second.id, elsewhere.id], outOfFoldersTo: work.id) == 2)
        #expect(current.sessions(inFolder: app.id).isEmpty)
        #expect(store.moveSessions([second.id], outOfFoldersTo: UUID()) == 0)
    }

    @Test func movingUpAndDownStaysInsideTheFolder() throws {
        let app = try add("app")
        let first = try session(in: app), loose = try session(), second = try session(in: app)
        store.reorderSession(second.id, .up)
        #expect(current.sessions(inFolder: app.id).map(\.id) == [second.id, first.id])
        store.reorderSession(second.id, .up)
        #expect(current.sessions(inFolder: app.id).map(\.id) == [second.id, first.id])
        #expect(current.looseSessions.map(\.id) == [loose.id])
    }

    @Test func theViewOfAFolderSendsNewSessionsToItsWorkspaceAndGoesAwayWithIt() throws {
        let app = try add("app")
        let other = try #require(store.workspaces.first { $0.name == "other" })
        let elsewhere = try #require(store.addSession(toWorkspace: other.id, cwd: "/tmp"))
        store.selectSession(elsewhere.id)
        #expect(store.showFolder(app.id))
        #expect(!store.showFolder(UUID()))
        #expect(store.windowView == .folder && store.currentWorkspaceID == work.id)
        #expect(store.showOwnFolder(of: work.id, at: root.path) && !store.showOwnFolder(of: UUID(), at: root.path))
        #expect(store.shownFolderID == work.id && store.shownFolderPage?.filesRoot == root.path)
        store.removeWorkspace(work.id)
        #expect(store.windowView == .terminal && store.currentWorkspaceID == other.id && store.shownFolderPage == nil)
    }

    @Test func theTreeReportsFoldersAndWhatIsShown() throws {
        let loose = try session()
        let app = try add("app")
        let inside = try session(in: app)
        store.showFolder(app.id)
        let tree = store.controlTree(paneForeground: { _ in nil })
        let node = try #require(tree.workspaces.first { $0.id == work.id.uuidString })
        #expect(node.folders == [ControlFolderNode(app, in: current)])
        #expect(node.folders?.first?.sessions == [inside.id.uuidString])
        #expect(node.sessions.map(\.id) == [inside.id.uuidString, loose.id.uuidString])
        #expect(node.sessions.map(\.folder) == [app.id.uuidString, nil])
        #expect(tree.windowView == "folder" && tree.shownFolder == app.id.uuidString && tree.shownChat == nil)
        #expect(tree.workspaces.first { $0.name == "other" }?.folders == nil)
    }
}
