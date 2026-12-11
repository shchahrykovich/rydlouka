import Foundation
import Testing
@testable import agtermCore

@MainActor
struct OpenSessionRowTests {
    private func directory(_ name: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("open-row-\(UUID().uuidString)/\(name)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath().path
    }

    @Test(arguments: [("✳ Fix the sync", "Fix the sync"), ("⠂ Working", "Working"), ("· idle", "idle"), ("🚀 Launch", "🚀 Launch"),
                      ("# general", "# general"), ("✳", "✳"), ("✳ ", "✳ "), ("✳fix", "✳fix"), ("", "")])
    func aSignThatAProgramPutsBeforeTheTitleIsLeftOut(title: String, name: String) {
        #expect(OpenSessionRow.withoutLeadingSign(title) == name)
    }

    @Test func aNameTheUserGaveIsShownAsItIs() {
        #expect(OpenSessionRow.name(of: Session(initialCwd: "/tmp", customName: "✳ mine")) == "✳ mine")
    }

    @Test func aSessionNamesItsProjectAndADifferentFolder() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "Site").id
        let same = try store.addFolder(directory("site"), toWorkspace: work).get(), other = try store.addFolder(directory("docs"), toWorkspace: work).get()
        func place(_ folder: WorkspaceFolder?) throws -> String {
            let session = try #require(store.addSession(toWorkspace: work, cwd: "/w", select: false, folderID: folder?.id))
            return OpenSessionRow.place(of: session, in: try #require(store.workspace(forSession: session.id)))
        }
        #expect(try place(nil) == "Site")
        #expect(try place(same) == "Site")
        #expect(try place(other) == "Site / docs")
    }

    @Test func aTopLevelSessionNamesItsDirectory() throws {
        let store = makeStore()
        store.ensureRoot()
        let root = try #require(store.rootWorkspace)
        let home = NSHomeDirectory()
        for (cwd, text) in [(home + "/notes", "~/notes"), (home, "~"), (home + "2/notes", home + "2/notes")] {
            let session = try #require(store.addSession(toWorkspace: root.id, cwd: cwd, select: false))
            #expect(OpenSessionRow.place(of: session, in: try #require(store.rootWorkspace)) == text)
        }
    }

    @Test func oneRowStandsForAWorkspaceAndItsOnlyFolderOfTheSameName() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "Site").id
        func folder() -> String? { store.workspaces.first { $0.id == work }?.folderOfTheSameName?.name }
        #expect(folder() == nil)
        _ = try store.addFolder(directory("site"), toWorkspace: work).get()
        #expect(folder() == "site")
        _ = try store.addFolder(directory("docs"), toWorkspace: work).get()
        #expect(folder() == nil)
    }
}
