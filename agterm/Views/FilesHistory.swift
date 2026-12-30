import AppKit
import agtermCore
import SwiftUI

/// FilesHistory is what a Files page's History switch shows: the commits of the folder, or of one file in it, and beside
/// them what the picked one changed. It only reads the repository.
@MainActor
@Observable
final class FilesHistory {
    /// Line is one commit in the list, with the day above the first of each and the graph beside it.
    struct Line: Identifiable {
        let commit: FolderCommit
        let day: String?
        let graph: FolderGraph.Row?
        /// above is the row before it, whose lines pass the day.
        let above: FolderGraph.Row?
        var id: String { commit.id }
    }

    var isShown = false
    var scope = FolderHistory.Scope()
    var found: FolderHistory? { didSet { lines = Self.lines(found?.commits ?? [], drawn: scope.file == nil && scope.filter.isEmpty) } }
    private(set) var lines: [Line] = []
    /// picked is a commit's hash, or `FolderState.uncommitted`.
    var picked: String?
    var change: FolderChange?
    /// file is the one whose lines show below the commit, or of all of them the one at the top of the view.
    var file: String?
    /// showsAll is the switch between all the files of a commit and one of them.
    var showsAll = HistoryLayout.shared.showsAll
    /// stack is the commit's files on screen, nil while one of them shows alone.
    var stack: NativeFileStack?
    /// answers are what was read of them.
    @ObservationIgnored var answers: [String: (file: FolderChange.File, changes: FileChanges?, problem: String?)] = [:]
    /// problem says why the commits could not be read, changeProblem why the picked one could not.
    var problem: String?
    var changeProblem: String?
    var scrollRequest = 0
    /// kept is the file shown before, which comes back with the files.
    @ObservationIgnored var kept: String?
    /// drawn is the commit whose lines are on screen.
    @ObservationIgnored var drawn: String?
    @ObservationIgnored var version: Int?
    @ObservationIgnored var reading: Task<Void, Never>?
    /// isReading and isChanging keep a refresh from ending a slow read again and again.
    @ObservationIgnored var isReading = false
    @ObservationIgnored var isChanging = false
    @ObservationIgnored var changing: Task<Void, Never>?
    @ObservationIgnored var showing: Task<Void, Never>?

    var isUncommitted: Bool { picked == FolderState.uncommitted }
    /// shown is the file whose lines show, as the picked commit names it.
    var shown: FolderChange.File? { change?.files.first { $0.path == file } }

    func stop() {
        reading?.cancel()
        changing?.cancel()
        showing?.cancel()
    }

    private static func lines(_ commits: [FolderCommit], drawn: Bool) -> [Line] {
        let rows = drawn ? FolderGraph.rows(commits) : [], calendar = Calendar.current
        return commits.indices.map { index in
            let date = commits[index].date, starts = index == 0 || !calendar.isDate(date, inSameDayAs: commits[index - 1].date)
            return Line(commit: commits[index], day: starts ? day(date, calendar) : nil, graph: drawn ? rows[index] : nil, above: drawn && index > 0 ? rows[index - 1] : nil)
        }
    }

    private static func day(_ date: Date, _ calendar: Calendar) -> String {
        let form = Date.FormatStyle.dateTime.day().month(.wide)
        let text = date.formatted(calendar.isDate(date, equalTo: .now, toGranularity: .year) ? form : form.year())
        return calendar.isDateInToday(date) ? "Today, \(text)" : calendar.isDateInYesterday(date) ? "Yesterday, \(text)" : text
    }
}

extension FilesPage {
    /// canShowHistory is false in a review, which shows copies of files, and outside git.
    var canShowHistory: Bool { hasSizes && model.isGit }

    /// isGone is a file not on disk; one only the history has is in no row of the tree.
    func isGone(_ path: String) -> Bool { model.tree.entry(path).map { $0.mark == .deleted } ?? model.history.isShown }

    func setHistory(_ on: Bool) {
        let history = model.history
        guard on != history.isShown, !on || canShowHistory else { return }
        if shown?.holdsFocus == true || filesView.filterFocused { focusTree() }
        if on {
            setSizes(false)
            history.kept = stowFile()
        }
        history.isShown = on
        if on {
            readHistory()
            showChange(at: history.file)
        } else {
            history.stop()
            (history.isReading, history.isChanging) = (false, false)
            filesView.hole = nil
            returnFile(history.kept)
        }
        reportTree()
    }

    /// showFiles leaves the sizes or the history.
    func showFiles() {
        setSizes(false)
        setHistory(false)
    }

    /// forgetHistory drops what was read, for another worktree.
    func forgetHistory() {
        let isShown = model.history.isShown
        model.history.stop()
        model.history = FilesHistory()
        model.history.isShown = isShown
    }

    /// shownFilter is the text in the filter field on screen.
    var shownFilter: String { model.history.isShown ? model.history.scope.filter : model.tree.filter }

    func reportHistory(in state: inout FolderState) {
        let history = model.history
        guard history.isShown else { return }
        (state.history, state.commit, state.historyFile, state.historyView) = (true, history.picked, history.scope.file, history.stacks ? .all : .one)
        (state.shown, state.showsChanges) = (history.kept, false)
    }

    /// restoreHistory goes on where the page was left on another screen.
    func restoreHistory(_ state: FolderState) {
        guard state.history == true else { return }
        let history = model.history
        (history.picked, history.scope.file) = (state.commit, state.historyFile)
        if let view = state.historyView, state.historyFile == nil { history.showsAll = view == .all }
        history.isShown = true
        history.kept = state.shown
    }

    /// refreshHistory looks for new commits with each reading of the folder.
    func refreshHistory() {
        if model.history.isShown, !model.history.isReading { readHistory() }
    }

    /// readHistory reads the commits again; those shown stay until the new ones are there.
    func readHistory() {
        let history = model.history
        guard isOpened, hasSizes else { return }
        history.reading?.cancel()
        history.isReading = true
        let scope = history.scope, version = history.version
        history.reading = Task { [weak self, ask, root] in
            if !scope.filter.isEmpty, version == nil { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let answer = await ask(.history(root: root, scope: scope, known: version))
            guard let self, !Task.isCancelled, !closed, history === model.history else { return }
            history.isReading = false
            guard case .history(let newest, let found) = answer else {
                history.problem = Self.reason(answer)
                return
            }
            history.problem = nil
            history.version = newest
            if let found { history.found = found }
            guard history.isShown else { return }
            pickFirst()
            if history.isUncommitted, !history.isChanging { readChange() }
        }
    }

    static func reason(_ answer: FolderAnswer) -> String {
        guard case .failed(let reason) = answer else { return OverlayHtmlError.folderUnread }
        return reason == PageServeFrame.notFolderPage ? "Update Rydlouka on the machine with this folder to see its history" : reason
    }

    // the changes on disk come first, and go once they are committed
    private func pickFirst() {
        let history = model.history
        guard let found = history.found else { return }
        if history.picked == nil || history.isUncommitted && found.changed == 0 {
            history.picked = found.changed > 0 ? FolderState.uncommitted : found.commits.first?.id
            readChange()
            reportTree()
        } else if history.change == nil, history.changeProblem == nil {
            readChange()
        }
    }

    func pick(commit id: String) {
        let history = model.history
        filesView.onUserInput?()
        focusTree()
        guard id != history.picked else { return }
        history.picked = id
        readChange()
        reportTree()
    }

    private func readChange() {
        let history = model.history, picked = history.picked
        history.changing?.cancel()
        guard let picked else {
            history.change = nil
            return clearCommitted("No commits yet")
        }
        history.isChanging = true
        history.changing = Task { [weak self, ask, root] in
            let answer = await ask(.change(root: root, commit: picked == FolderState.uncommitted ? nil : picked))
            guard let self, !Task.isCancelled, !closed, history === model.history else { return }
            history.isChanging = false
            guard history.isShown else { return }
            guard case .change(let change) = answer else {
                history.changeProblem = Self.reason(answer)
                history.change = nil
                return clearCommitted(history.changeProblem)
            }
            history.changeProblem = nil
            let before = (commit: history.change?.commit?.id, file: history.shown)
            if let id = change.commit?.id { history.picked = id }
            guard change != history.change else { return reportTree() }
            history.change = change
            if history.stacks {
                showAll(change)
                return reportTree()
            }
            // the same file as before when this commit changed it too
            let own = history.scope.file.flatMap { file in history.found?.commits.first { $0.id == change.commit?.id }?.file?.path ?? file }
            let next = change.files.first { $0.path == (own ?? history.file) } ?? (own == nil ? change.files.first : nil)
            guard let next else {
                history.file = nil
                return clearCommitted("No files changed here")
            }
            if next != before.file || change.commit?.id != before.commit { show(next) }
            reportTree()
        }
    }

    /// show brings the lines the picked commit changed in `file`; what is on screen stays until they are there.
    func show(_ file: FolderChange.File) {
        let history = model.history, picked = history.picked
        history.file = file.path
        history.showing?.cancel()
        history.showing = Task { [weak self, ask, root] in
            let answer = await ask(.committed(root: root, commit: picked == FolderState.uncommitted ? nil : picked, path: file.path))
            guard let self, !Task.isCancelled, !closed, history === model.history, history.isShown else { return }
            guard case .file(let found) = answer else {
                return clearCommitted(Self.reason(answer))
            }
            showCommitted(file.path, found, of: picked)
        }
        reportTree()
    }

    /// pick(file:) is `show` for a click on the commit's list of files.
    func pick(file: FolderChange.File) {
        filesView.onUserInput?()
        focusTree()
        if model.history.stack != nil { goTo(file) } else { show(file) }
    }

    private func goTo(_ file: FolderChange.File) {
        model.history.file = file.path
        model.text?.go(toFile: file.path)
    }

    /// showHistory leads to the commits that changed the file at `path`, nil for the whole folder's.
    func showHistory(of path: String?) {
        var scope = FolderHistory.Scope(ref: model.history.scope.ref, file: path)
        scope.all = path == nil && model.history.scope.all
        lookAt(scope)
        setHistory(true)
    }

    /// showHistory(ofBranch:) leads to the commits of a branch, nil for every one.
    func showHistory(ofBranch ref: String?) {
        var scope = FolderHistory.Scope(ref: ref, file: ref == nil ? nil : model.history.scope.file)
        scope.all = ref == nil
        lookAt(scope)
        setHistory(true)
    }

    func filterHistory(_ text: String) {
        var scope = model.history.scope
        guard text != scope.filter else { return }
        (scope.filter, scope.limit) = (NativeTextPage.capped(text), FolderHistory.Scope.page)
        lookAt(scope, repicks: false)
    }

    /// readMore adds the commits below the last one shown.
    func readMore() {
        guard let found = model.history.found, found.hasMore, model.history.scope.limit <= found.commits.count else { return }
        var scope = model.history.scope
        scope.limit += FolderHistory.Scope.page
        lookAt(scope, repicks: false)
    }

    // a filter or more of the list leaves the picked commit on screen
    private func lookAt(_ scope: FolderHistory.Scope, repicks: Bool = true) {
        let history = model.history
        guard scope != history.scope else { return }
        history.scope = scope
        history.version = nil
        if repicks { (history.found, history.picked, history.change, history.file) = (nil, nil, nil, nil) }
        if history.isShown { readHistory() }
        reportTree()
    }

    /// move(byCommits:) steps the list, the changes not committed being its first row.
    func move(byCommits step: Int) {
        let history = model.history, ids = (history.found?.changed ?? 0 > 0 ? [FolderState.uncommitted] : []) + history.lines.map(\.id)
        guard !ids.isEmpty else { return }
        let next = ids.firstIndex { $0 == history.picked }.map { min(max(0, $0 + step), ids.count - 1) } ?? 0
        guard ids[next] != history.picked else { return }
        history.picked = ids[next]
        history.scrollRequest += 1
        readChange()
        reportTree()
    }

    func move(byFiles step: Int) {
        let history = model.history, files = history.change?.files ?? []
        guard let at = files.firstIndex(where: { $0.path == history.file }), files.indices.contains(at + step) else { return }
        if history.stack != nil { goTo(files[at + step]) } else { show(files[at + step]) }
    }

    /// historyKey is `key` while the commits show: the arrows move through them and through the picked one's files.
    func historyKey(_ event: NSEvent) -> Bool {
        if FilesView.switches(event) { focusText(); return true }
        if event.characters == "/" { focusFilter(); return true }
        switch event.keyCode {
        case 125: move(byCommits: 1)
        case 126: move(byCommits: -1)
        case 123: move(byFiles: -1)
        case 124: move(byFiles: 1)
        case 36, 76: focusText()
        default:
            guard !event.modifierFlags.contains(.shift) else { return false }
            switch Self.letter(of: event) {
            case "j": move(byCommits: 1)
            case "k": move(byCommits: -1)
            case "h": move(byFiles: -1)
            case "l": move(byFiles: 1)
            case "]": nativeText?.moveChange(forward: true)
            case "[": nativeText?.moveChange(forward: false)
            default: return switchKey(event)
            }
        }
        return true
    }

    /// history is `setHistory` for a command, answered once the wanted commit is there.
    func history(_ mode: ControlToggleMode, to target: FolderHistoryTarget) async -> Result<Bool, FolderPageFailure> {
        func refused(_ message: String) -> Result<Bool, FolderPageFailure> { .failure(.init(message: message)) }
        guard hasSizes else { return refused(OverlayHtmlError.noHistory) }
        await finishReading()
        guard !closed, isOpened else { return refused(OverlayHtmlError.folderMoved) }
        guard model.isGit else { return refused(OverlayHtmlError.folderWithoutGit) }
        let history = model.history, on = mode.desiredValue(current: history.isShown)
        guard on else {
            setHistory(false)
            return .success(false)
        }
        // a commit named without a file is one of the folder's
        if target.isAimed, target.file != history.scope.file { showHistory(of: target.file) } else { setHistory(true) }
        await history.reading?.value
        if let problem = history.problem { return refused(problem) }
        let before = history.picked
        if let commit = target.commit, commit != before {
            guard commit != FolderState.uncommitted || history.found?.changed ?? 0 > 0 else { return refused("everything is committed") }
            history.picked = commit
            readChange()
        }
        await history.changing?.value
        if let view = target.view { setAllFiles(view == .all, remembered: false) }
        await history.showing?.value
        guard history === model.history, history.isShown, !closed else { return refused(OverlayHtmlError.folderMoved) }
        if let problem = history.changeProblem {
            // a commit that is not there leaves the one shown
            (history.picked, history.changeProblem) = (before, nil)
            readChange()
            return refused(problem)
        }
        history.scrollRequest += 1
        reportTree()
        return .success(true)
    }
}

extension FilesPage {
    /// stowFile takes the picked file off the screen for a commit's, keeping its page and with it the place in it, and
    /// returns its path.
    func stowFile() -> String? {
        endOpening()
        let path = model.shownPath ?? left?.path
        if preview?.state == .loaded, !overlay.showsChanges {
            closeParked()
            parked = preview
            detach()
            parked?.page?.setOnScreen(false)
            preview = nil
        }
        // leaving the history shows the files, not their changes
        model.showsDiff = false
        clearCommitted(nil)
        return path
    }

    /// returnFile puts the file `stowFile` took away back, or the one selected since.
    func returnFile(_ path: String?) {
        clearCommitted(Self.nothingPicked)
        if parked != nil { model.shownPath = path }
        openTarget()
    }

    /// clearCommitted leaves `message` where a commit's file showed.
    func clearCommitted(_ message: String?) {
        retire()
        (model.history.stack, model.history.answers) = (nil, [:])
        (model.shownPath, shownFile, stamp, showing, model.changeNote, model.message) = (nil, nil, nil, nil, nil, message)
        if let overlay = store?.pickFile(id, nil) { self.overlay = overlay }
        reportShown()
    }

    /// showCommitted shows the lines a commit changed in the file at `path`.
    func showCommitted(_ path: String, _ found: FolderAnswer.File, of commit: String?) {
        let diff = found.changes?.diff, isSame = path == model.shownPath && commit == model.history.drawn
        model.history.drawn = commit
        if isSame, let diff, let preview, let text = preview.page?.nativeText {
            text.changes = diff
            preview.reload(at: nil)
            return
        }
        let takesKeys = preview?.page?.holdsFocus == true
        clearCommitted(found.changes?.note ?? "No lines to show")
        (model.shownPath, shownFile, model.changeNote) = (path, found.path ?? root + "/" + path, found.changes?.note)
        defer { reportShown() }
        let source = HtmlSource.text(path: shownFile ?? path, line: nil)
        guard let diff, let overlay = store?.pickFile(id, replica == nil ? source : source.replicated, changes: true),
              let picked = overlay.pickedPage(state: .loading, error: nil) else { return }
        self.overlay = overlay
        entersText = takesKeys
        mount(picked, diff)
    }
}
