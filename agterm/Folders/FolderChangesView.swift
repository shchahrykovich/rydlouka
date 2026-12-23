import agtermCore
import SwiftUI

extension FolderBrowser {
    /// Reads the changes until the list goes away. A large repository takes seconds, so the pause grows with the read.
    func watchChanges() async {
        while !Task.isCancelled {
            let start = ContinuousClock.now
            let read = Task.detached(priority: .userInitiated) { [root] in FolderGit.read(root) }
            let next = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard !Task.isCancelled else { return }
            if changes != next { changes = next }
            hasReadChanges = true
            changeReads += 1
            await measureWorktrees()
            try? await Task.sleep(for: max(.seconds(3), (ContinuousClock.now - start) * 4))
        }
    }

    private func measureWorktrees() async {
        for work in changes?.worktrees ?? [] where work.isInMain && worktreeBytes[work.path] == nil {
            let count = Task.detached(priority: .utility) { FolderSizes.count(work.path)?.total }
            let bytes = await withTaskCancellationHandler { await count.value } onCancel: { count.cancel() }
            guard let bytes else { return }
            worktreeBytes[work.path] = bytes
        }
    }

    func toggleGroup(_ group: String) {
        if openGroups.remove(group) == nil { openGroups.insert(group) }
    }
}

struct FolderChangesList: View {
    let browser: FolderBrowser
    let chromeText: Color

    private static let deletedShown = 20

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let changes = browser.changes {
                        content(changes)
                    } else if browser.hasReadChanges {
                        note("This folder is not in a git repository")
                    } else {
                        note("Reading the changes…")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            if let changes = browser.changes {
                FolderListFooter {
                    Text(changes.uncommitted.isEmpty ? "Everything is committed" : "\(changes.uncommitted.count.of("file")) not committed").opacity(0.6)
                }
            }
        }
        .task { await browser.watchChanges() }
        .accessibilityIdentifier("folder-changes")
    }

    @ViewBuilder private func content(_ changes: FolderChanges) -> some View {
        let review = changes.worktrees.filter { !$0.isInMain }, merged = changes.worktrees.filter(\.isInMain)
        if !changes.worktrees.isEmpty { title("Not committed") }
        files(changes.uncommitted, in: nil, group: "")
        if fitting(changes.uncommitted).isEmpty {
            note(browser.query.isEmpty ? "No changes since the last commit" : "No changed file has this name")
        }
        if !review.isEmpty {
            title("To review")
            ForEach(review) { work in
                worktree(work)
                if browser.openGroups.contains(work.path) || !browser.query.isEmpty { files(work.changes, in: work, group: work.path) }
            }
        }
        if !merged.isEmpty {
            let bytes = merged.compactMap { browser.worktreeBytes[$0.path] }.reduce(0, +)
            title("Already in \(changes.main ?? "main")", detail: bytes > 0 ? bytes.formatted(.byteCount(style: .file)) : nil)
            ForEach(merged) { worktree($0) }
        }
    }

    private func fitting(_ changes: [FolderChange]) -> [FolderChange] {
        let words = browser.query.lowercased().split(separator: " ")
        return words.isEmpty ? changes : changes.filter { change in words.allSatisfy { change.path.lowercased().contains($0) } }
    }

    @ViewBuilder private func files(_ changes: [FolderChange], in work: WorktreeWork?, group: String) -> some View {
        let changes = fitting(changes)
        let deleted = changes.count { $0.kind == .deleted }
        let folds = deleted > Self.deletedShown && browser.query.isEmpty
        let isOpen = browser.openGroups.contains(group + "/deleted")
        ForEach(folds ? changes.filter { $0.kind != .deleted } : changes) { row($0, in: work) }
        if folds {
            Button { browser.toggleGroup(group + "/deleted") } label: {
                HStack(spacing: 5) {
                    chevron(isOpen)
                    Text("\(deleted) deleted files").opacity(0.7)
                    Spacer(minLength: 0)
                }
                .padding(.leading, work == nil ? 6 : 20)
                .frame(height: 25)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen { ForEach(changes.filter { $0.kind == .deleted }) { row($0, in: work) } }
        }
    }

    private func row(_ change: FolderChange, in work: WorktreeWork?) -> some View {
        let shown = FolderBrowser.ShownChange(change: change, tree: work?.path ?? browser.root, work: work)
        let isSelected = browser.shownChange?.change.path == change.path && browser.shownChange?.work?.path == work?.path
        return Button { browser.shownChange = shown } label: {
            HStack(spacing: 6) {
                Text(change.kind.letter).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(change.kind.color).frame(width: 12)
                FolderNameLine(path: String(change.path.dropFirst(shown.tree.count + 1)))
                    .strikethrough(change.kind == .deleted, color: chromeText.opacity(0.4))
                    .opacity(isSelected ? 1 : change.kind == .deleted ? 0.6 : 0.85)
                FolderLineCounts(change: change)
            }
            .padding(.leading, work == nil ? 6 : 20)
            .padding(.trailing, 8)
            .frame(height: 25)
            .background(FolderRowBackground(chromeText: chromeText, isSelected: isSelected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { if change.kind != .deleted { FolderFileMenu(path: change.path, isDirectory: false, browser: browser) } }
        .accessibilityValue(change.kind.word)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("folder-change")
    }

    private func worktree(_ work: WorktreeWork) -> some View {
        let isOpen = browser.openGroups.contains(work.path)
        return Button { if !work.changes.isEmpty { browser.toggleGroup(work.path) } } label: {
            HStack(alignment: .top, spacing: 5) {
                chevron(isOpen).opacity(work.changes.isEmpty ? 0 : 1).padding(.top, 5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: work.name).truncationMode(.middle)
                    Text(detail(work)).font(.system(size: 11)).opacity(0.55)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .opacity(work.isInMain ? 0.6 : 0.9)
            .padding(.leading, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(work.path)
        .contextMenu { Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: work.path)]) } }
        .accessibilityIdentifier("folder-worktree")
    }

    private func detail(_ work: WorktreeWork) -> String {
        let age = work.lastCommit?.formatted(.relative(presentation: .named))
        if work.isInMain { return [browser.worktreeBytes[work.path]?.formatted(.byteCount(style: .file)), age].compactMap { $0 }.joined(separator: " · ") }
        let commits = work.commits == 0 ? "not committed" : work.commits.of("commit")
        let files = work.changes.count.of("file")
        return [work.isCommittedOnly ? "this folder" : nil, commits, files, age].compactMap { $0 }.joined(separator: " · ")
    }

    private func chevron(_ isOpen: Bool) -> some View {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(isOpen ? 90 : 0)).opacity(0.5).frame(width: 10)
    }

    private func title(_ text: String, detail: String? = nil) -> some View {
        HStack {
            Text(text).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 6)
            if let detail { Text(detail).font(.system(size: 11)) }
        }
        .opacity(0.6)
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func note(_ text: String) -> some View { Text(text).opacity(0.5).padding(8) }
}

/// Lines added and removed, when they were counted.
struct FolderLineCounts: View {
    let change: FolderChange

    var body: some View {
        HStack(spacing: 5) {
            if let added = change.added, added > 0 { Text(verbatim: "+\(added)").foregroundStyle(Color(nsColor: MarkColor.done)) }
            if let removed = change.removed, removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(Color(nsColor: MarkColor.waiting)) }
        }
        .font(.system(size: 11).monospacedDigit())
        .fixedSize()
    }
}

private extension FolderChange.Kind {
    var letter: String {
        switch self {
        case .changed: "M"
        case .added: "A"
        case .deleted: "D"
        }
    }

    var word: String {
        switch self {
        case .changed: "Changed"
        case .added: "New"
        case .deleted: "Deleted"
        }
    }

    var color: Color {
        switch self {
        case .changed: Color(nsColor: MarkColor.waiting)
        case .added: Color(nsColor: MarkColor.done)
        case .deleted: Color(nsColor: MarkColor.notifications)
        }
    }
}

/// The chosen change: what it is compared with, what can be done with it, and its lines.
struct FolderChangeView: View {
    let browser: FolderBrowser
    let folder: WorkspaceFolder
    let store: AppStore
    let theme: HtmlOverlayTheme
    let onShow: (String) -> Void
    let onClose: () -> Void

    var body: some View {
        if let shown = browser.shownChange {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(comparison(shown)).opacity(0.65).lineLimit(1).truncationMode(.middle)
                    FolderLineCounts(change: shown.change)
                    Spacer(minLength: 12)
                    if let work = shown.work, !work.isCommittedOnly {
                        Button("New Session Here") { openSession(in: work) }
                        Button("Open in \(FolderOpener.chosenName)") { openTree(work) }
                    } else if shown.change.kind != .deleted {
                        Button("Show File") { onShow(shown.change.path) }
                    }
                }
                .controlSize(.small)
                .padding(.horizontal, 14)
                .frame(height: 40)
                PageLine()
                FolderPatchView(name: shown.change.path, version: browser.changeReads, theme: theme, onClose: onClose) {
                    FolderGit.patch(of: shown.change, in: shown.tree, since: shown.work?.since, committedOnly: shown.work?.isCommittedOnly == true)
                }
                .id(shown.tree + "\n" + shown.change.path)
            }
        } else {
            Text(browser.changes == nil ? "" : "Choose a changed file").opacity(0.5)
        }
    }

    private func comparison(_ shown: FolderBrowser.ShownChange) -> String {
        guard let work = shown.work else { return "Compared with the last commit" }
        return "\(work.name) compared with \(browser.changes?.main ?? "main")"
    }

    private func openSession(in work: WorktreeWork) {
        guard let workspace = store.folder(withID: folder.id)?.workspace.id,
              store.addSession(toWorkspace: workspace, cwd: work.path, folderID: folder.id) != nil else { return NSSound.beep() }
        store.setFolderExpanded(folder.id, expanded: true)
    }

    private func openTree(_ work: WorktreeWork) {
        Task {
            do {
                _ = try await FolderOpener.open(work.path)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

/// A patch as a page; `read` runs again for each `version`.
struct FolderPatchView: View {
    let name: String
    let version: Int
    let theme: HtmlOverlayTheme
    let onClose: () -> Void
    let read: @Sendable () -> String
    @State private var document: FolderDocument?

    var body: some View {
        ZStack {
            switch document {
            case nil: Color.clear
            case .failure(let message): Text(message).opacity(0.6).padding(24)
            case .some(let document):
                FolderWebView(shown: .init(file: name, revision: 0, document: document), root: name, theme: theme, onShow: { _ in }, onClose: onClose)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: version) {
            let style = MarkdownAssets.shared.textStyle
            let next = await Task.detached(priority: .userInitiated) { [read] () -> FolderDocument in
                let patch = read()
                if patch.isEmpty { return .failure("There are no lines to compare: the file is empty, or it is not text.") }
                if patch.utf8.count > TextPage.maxBytes { return .failure("The change is too large to show.") }
                return .page(html: TextPage.html(text: patch, language: TextPage.diffLanguage, line: nil, style: style, wrap: true, bare: true), script: .text)
            }.value
            if !Task.isCancelled, next != document { document = next }
        }
        .accessibilityIdentifier("folder-patch")
    }
}
