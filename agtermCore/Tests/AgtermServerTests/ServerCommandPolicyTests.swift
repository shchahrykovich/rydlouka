import Testing
@testable import AgtermServerKit
import agtermCore

struct ServerCommandPolicyTests {
    private static let refusedByDesign: [String: Set<Command>] = [
        "Mac view state of a server window": [
            .sessionBackground, .sessionCollapse, .sessionExpand, .workspaceFocus, .workspaceFilter,
            .sessionDetach, .sessionReattach, .workspaceDetach, .workspaceReattach, .workspaceCollapse, .workspaceExpand,
            .windowRemoteDismiss, .windowRemoteReconnect,
        ],
        "Mac selection and clipboard": [.sessionCopy, .sessionPaste, .sessionSelectAll, .sessionSearch, .sessionOverlayCopy, .sessionOverlayText],
        "needs the daemon to report bracketed paste mode": [.sessionPasteText],
        "moves what a Mac shows": [.sessionFocus, .sessionSelect, .sessionGo, .sessionLead, .sessionResize, .workspaceSelect, .workspaceGo],
        "Finder on the Mac": [.sessionReveal],
        "pages render on a viewing device": [.sessionOverlayPage, .sessionOverlayCall],
        "Mac app relaunch": [.restoreMode, .restoreCapture, .restoreClear, .zmxReset, .sessionRestore],
        "the Mac app's own updater": [.updateCheck],
        "the Mac app's own router": [.routerAdd, .routerRemove, .routerList, .routerStatus, .routerTrust],
        "folders and chats of a Mac window": [.folderAdd, .folderRemove, .folderList, .folderShow, .folderTask, .folderMove, .folderSession, .folderTake, .folderOpen,
                                              .folderButtons, .workspaceButtons, .workspaceDirectory,
                                              .resourceList, .resourceAdd, .resourceSet, .resourceShow, .resourceStart, .resourceStop, .resourceRemove,
                                              .chatList, .chatNew, .chatSend, .chatRead, .chatShow, .chatRename, .chatRemove, .chatWaits],
        "the Mac app's own scheduled jobs": Set(AutomationCommand.all),
        "makes a Mac viewer": [.zmxAttach, .zmxAttachGroup, .sessionRemoteNew],
        "a viewer's stream to its origin": [.sessionReconnect],
        "UI-test seam": [.debugAppearance],
        "no remotes.conf on a server": [.remoteList],
        "a Mac's own page pin; the owner approved no remote path": [.sessionOverlayPin],
        "deferred to docs/backlog/server-user-event-hooks.md": [.hooksList, .hooksReload],
    ]

    @Test func everyCommandIsServedWindowOnlyOrRefusedByDesign() {
        let misclassified = Command.allCases.filter { command in
            let places = [ServerCommandPolicy.served.contains(command), HeadlessCommandPolicy.physicalWindowRefusal(command) != nil]
                + Self.refusedByDesign.values.map { $0.contains(command) }
            return places.count { $0 } != 1
        }

        #expect(misclassified.map(\.rawValue) == [])
    }
}
