import agtermCore
import Foundation

/// HistoryLayout remembers how the last History page showed a commit's files.
@MainActor
final class HistoryLayout {
    static let shared = HistoryLayout()
    var showsAll = true { didSet { if showsAll != oldValue { save?(showsAll) } } }
    var save: ((Bool) -> Void)?
}

extension FilesHistory {
    /// stacks is whether a commit's files show one under another: a page limited to one file has only that one.
    var stacks: Bool { showsAll && scope.file == nil }
}

// MARK: - all files of a commit

extension FilesPage {
    /// setAllFiles shows a commit's files one under another, or one of them beside their list. Either way starts at the file
    /// that was in view. A command's choice is for its page alone.
    func setAllFiles(_ on: Bool, remembered: Bool = true) {
        let history = model.history
        guard history.isShown, history.scope.file == nil, on != history.showsAll else { return }
        history.showsAll = on
        if remembered { HistoryLayout.shared.showsAll = on }
        showChange(at: history.file)
        reportTree()
    }

    /// showChange puts the picked commit's lines on screen as the page shows them, from the file at `path` on.
    func showChange(at path: String? = nil) {
        let history = model.history
        guard let change = history.change else { return }
        let file = change.files.first { $0.path == path } ?? change.files.first
        if history.stacks { showAll(change, at: path) } else if let file { show(file) }
    }

    /// showAlone is a stack's way to one file.
    func showAlone(_ path: String) {
        model.history.file = path
        setAllFiles(false)
    }

    /// leaveHistory shows the file at `path` as it is now.
    func leaveHistory(for path: String) {
        showFiles()
        Task { [weak self] in _ = await self?.go(to: path) }
    }

    /// showLines reads the file at `path` of a stack that left it for a click.
    func showLines(of path: String) {
        let history = model.history
        guard let change = history.change, let stack = history.stack, stack.item(path) != nil else { return }
        stack.asked.insert(path)
        stack.loading.insert(path)
        showAll(change)
    }

    /// showAll reads the files of `change` and shows them together; what is on screen stays until they are there.
    func showAll(_ change: FolderChange, at path: String? = nil) {
        let history = model.history, picked = history.picked, isSame = history.stack != nil && history.drawn == picked
        let asked = isSame ? history.stack?.asked ?? [] : [], known = isSame ? history.answers : [:]
        let waits = FolderStack.waits(change.files, asked: asked)
        if !isSame { history.file = path ?? change.files.first?.path }
        history.showing?.cancel()
        history.showing = Task { [weak self, ask, root] in
            // another commit's files do not stay for long under this one's name
            let clearing = isSame ? nil : Task { @MainActor [weak self] in
                guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
                self?.awaitStack()
            }
            defer { clearing?.cancel() }
            let wanted = change.files.filter { waits[$0.path] == nil }
            var answers = known.filter { path, answer in answer.problem == nil && wanted.contains { $0.path == path && $0 == answer.file } }
            let commit = picked == FolderState.uncommitted ? nil : picked
            var left = wanted.filter { answers[$0.path] == nil }[...]
            if left.count > 1, case .changes(let found) = await ask(.committedAll(root: root, commit: commit, paths: left.map(\.path))) {
                for file in left { if let changes = found[file.path] { answers[file.path] = (file, changes, nil) } }
                left = left.filter { answers[$0.path] == nil }[...]
            }
            var bytes = answers.values.reduce(0) { $0 + ($1.changes?.patch?.count ?? 0) }
            await withTaskGroup(of: (FolderChange.File, FolderAnswer).self) { group in
                func next() {
                    guard bytes <= FolderStack.maxBytes || left.first.map({ asked.contains($0.path) }) == true, let file = left.popFirst() else { return }
                    group.addTask { (file, await ask(.committed(root: root, commit: commit, path: file.path))) }
                }
                // the machine with the folder answers a page eight at a time
                for _ in 0..<6 { next() }
                for await (file, answer) in group {
                    if case .file(let found) = answer { answers[file.path] = (file, found.changes, nil) } else { answers[file.path] = (file, nil, Self.reason(answer)) }
                    bytes += answers[file.path]?.changes?.patch?.count ?? 0
                    next()
                }
            }
            guard !Task.isCancelled else { return }
            var items: [NativeFileStack.Item] = [], changes: [FileChanges] = [], owners: [Int] = []
            bytes = 0
            for file in change.files {
                var item = NativeFileStack.Item(file: file, wait: waits[file.path])
                if let answer = answers[file.path] {
                    let size = answer.changes?.patch?.count ?? 0
                    if bytes + size > FolderStack.maxBytes, bytes > 0, !asked.contains(file.path) {
                        item.wait = .rest(FolderStack.changedLines(of: file))
                    } else if let found = answer.changes, found.diff != nil {
                        bytes += size
                        owners.append(items.count)
                        changes.append(found)
                    } else {
                        item.note = Self.sentence(answer.problem ?? answer.changes?.note ?? "no lines to show")
                    }
                } else if item.wait == nil {
                    item.wait = .rest(FolderStack.changedLines(of: file))
                }
                items.append(item)
            }
            let (diff, parts) = await Task.detached(priority: .userInitiated) { [changes] in FolderStack.joined(changes) }.value
            guard let self, !Task.isCancelled, !closed, history === model.history, history.isShown, history.stacks else { return }
            for (owner, part) in zip(owners, parts) {
                items[owner].parts = part
                if part.isEmpty { items[owner].note = "Its lines cannot be shown with the other files" }
            }
            clearing?.cancel()
            history.answers = answers
            showStack(items, diff, of: picked, at: path)
        }
        reportTree()
    }

    private static func sentence(_ note: String) -> String { note.prefix(1).uppercased() + note.dropFirst() }

    private func awaitStack() {
        let takesKeys = preview?.page?.holdsFocus == true
        clearCommitted("Reading the files…")
        entersText = takesKeys
    }

    private func showStack(_ items: [NativeFileStack.Item], _ diff: ReviewDiff, of commit: String?, at path: String?) {
        let history = model.history
        if let stack = history.stack, history.drawn == commit, let preview, let text = preview.page?.nativeText, text.stack === stack {
            stack.arriving = items
            text.changes = diff
            preview.reload(at: nil)
            return
        }
        let takesKeys = entersText || preview?.page?.holdsFocus == true
        clearCommitted(nil)
        history.drawn = commit
        guard !items.isEmpty else { return clearCommitted("No files changed here") }
        let source = HtmlSource.text(path: root, line: nil)
        guard let overlay = store?.pickFile(id, replica == nil ? source : source.replicated, changes: true),
              let picked = overlay.pickedPage(state: .loading, error: nil) else { return }
        self.overlay = overlay
        entersText = takesKeys
        let stack = NativeFileStack(items)
        if let path, path != items.first?.file.path { stack.held = (path, 0) }
        history.stack = stack
        mount(picked, diff)
        model.text?.lay(stack) { [model] in FilesStackHeader(model: model, stack: stack, path: $0) }
        followStack(stack)
    }

    // the file in view is the one the list marks and the other layout opens
    private func followStack(_ stack: NativeFileStack) {
        withObservationTracking { _ = stack.current } onChange: { [weak self, weak stack] in
            Task { @MainActor in
                guard let self, let stack, stack === self.model.history.stack else { return }
                if let current = stack.current, self.model.history.file != current { self.model.history.file = current }
                self.followStack(stack)
            }
        }
    }
}
