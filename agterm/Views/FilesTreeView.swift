import SwiftUI
import agtermCore

/// FilesModel is what a Files page's tree and strip show.
@MainActor
@Observable
final class FilesModel {
    weak var page: FilesPage?
    var tree = FileTree()
    var branch: String?
    var note: String?
    /// refusal says why a link was not followed, until the selection moves.
    var refusal: String?
    /// worktrees are the checkouts the page can move to, the shown one with the page's root as its path.
    var worktrees: [FileTreeListing.Worktree] = []
    var showsIgnored = false
    /// isGit is false where every file is listed, git's ignored ones too, one open folder at a time.
    var isGit = true
    /// showsDiff is the Diff switch, which stays as it was set from file to file.
    var showsDiff = false
    /// isWriting is true while a note is open, which the shown file has to stay for.
    var isWriting = false
    /// base is what the marks and the diff compare with, nil outside git and when git could not compare.
    var base: FileTreeListing.Base?
    /// changeNote is what the shown file's diff cannot show as lines.
    var changeNote: String?
    /// shownPath is the file beside the tree, relative to the root.
    var shownPath: String?
    var message: String?
    /// text is the shown file's own page when it is a text or markdown file.
    var text: NativeTextPage?
    /// cards is a folder review's page above a file without text of its own, with the cards and notes on it.
    var cards: NativeTextPage?
    /// notes counts a folder review's notes on each file.
    var notes: [String: Int] = [:]
    /// isCopy is true while the shown file is a review's copy of it, whatever the file holds now.
    var isCopy = false
    /// focused is true while the tree or its filter has the keyboard.
    var focused = false { didSet { page?.treeTook(keys: focused) } }
    var filterRequest = 0
    /// scrollRequest brings the selected row into view when the rows changed around it.
    var scrollRequest = 0
    var takesPointer = true
    var toolTipsShown = false
    var sizes = FilesSizes()
    var history = FilesHistory()
    var theme: NativeTextTheme

    init(theme: NativeTextTheme) { self.theme = theme }

    var foreground: Color { Color(nsColor: theme.textColor) }
    var background: Color { Color(nsColor: theme.backgroundColor) }
    var rule: Color { Color(nsColor: theme.ruleColor) }
    var accent: Color { Color(nsColor: theme.accentColor) }

    func color(of mark: FileTreeListing.Mark) -> Color {
        let color = switch mark {
        case .added, .untracked: theme.addedColor
        case .deleted, .conflict: theme.removedColor
        case .modified: theme.color(of: .note)
        case .renamed: theme.linkColor
        }
        return Color(nsColor: color)
    }
}

/// FilesTreeView is a Files page's tree under its filter field, drawn as a diff review's file list is.
struct FilesTreeView: View {
    let model: FilesModel
    @State private var hovered: String?
    private let rows = ListRows.shared

    var body: some View {
        let isHidden = model.sizes.isShown || model.history.isShown
        ZStack {
            // hidden and not removed, so it keeps its place
            tree.opacity(isHidden ? 0 : 1).allowsHitTesting(!isHidden).accessibilityHidden(isHidden)
            if model.sizes.isShown { FilesSizesList(model: model) } else if model.history.isShown { FilesHistoryList(model: model) }
        }
        .font(.system(size: rows.fontSize))
        .foregroundStyle(model.foreground)
        .background(model.foreground.opacity(0.04))
        .background(model.background)
        .overlay(alignment: .trailing) { Rectangle().fill(model.rule).frame(width: 1) }
        .environment(\.showsPointer, model.takesPointer)
    }

    private var tree: some View {
        VStack(spacing: 0) {
            FilesFilter(model: model, prompt: "Filter files", text: model.tree.filter, isShown: !model.sizes.isShown && !model.history.isShown,
                        change: { model.page?.filter($0) }, move: { model.page?.move(by: $0, repeated: $1) })
                .padding(6)
                .accessibilityIdentifier("files.filter")
            if !model.tree.base.isEmpty { narrowed }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.tree.rows) { line($0) }
                    }
                    .padding(.bottom, 6)
                }
                .contentShape(Rectangle())
                .contextMenu {
                    if model.page?.takesEdits == true {
                        newItems(nil)
                        paste(nil)
                        Divider()
                    }
                    refresh
                }
                .onChange(of: model.tree.selected) { if let path = model.tree.selected { proxy.scrollTo(path) } }
                .onChange(of: model.scrollRequest) { if let path = model.tree.selected { proxy.scrollTo(path, anchor: .center) } }
                .onChange(of: model.tree.filter) { if let path = model.tree.selected { proxy.scrollTo(path) } }
            }
            if let footer {
                Text(footer)
                    .font(.system(size: rows.small))
                    .foregroundStyle(model.foreground.opacity(0.6))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(model.rule).frame(height: 1) }
                    .accessibilityIdentifier("files.note")
            }
        }
        .accessibilityIdentifier("files.tree")
    }

    private var footer: String? {
        if let refusal = model.refusal { return refusal }
        let notes = [model.tree.matchesText, model.note].compactMap(\.self)
        return notes.isEmpty ? nil : notes.joined(separator: ", ")
    }

    // narrowing hides the rest of the tree, so the way back stays in sight
    private var narrowed: some View {
        Button { model.page?.narrow(to: "") } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)).frame(width: 11)
                Text(FileTree.shown(model.tree.base)).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
            }
            .foregroundStyle(model.foreground.opacity(0.6))
            .padding(.horizontal, 6)
            .frame(height: rows.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .toolTip("Show the Whole Folder", isShown: model.toolTipsShown)
        .accessibilityLabel("Show the Whole Folder")
        .accessibilityIdentifier("files.narrowed")
    }

    private func line(_ row: FileTree.Row) -> some View {
        let isSelected = row.path == model.tree.selected, isFolder = row.kind == .folder
        return Button { model.page?.clicked(row) } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(row.isOpen ? 90 : 0))
                    .foregroundStyle(model.foreground.opacity(0.6))
                    .opacity(isFolder ? 1 : 0)
                    .frame(width: 11)
                Image(systemName: FileTree.symbol(for: row))
                    .font(.system(size: 13))
                    .foregroundStyle(model.foreground.opacity(0.6))
                    .frame(width: 18)
                Text(row.name).lineLimit(1).truncationMode(.middle).strikethrough(row.mark == .deleted)
                Spacer(minLength: 0)
                if let notes = model.notes[row.path] {
                    HStack(spacing: 3) { Image(systemName: "text.bubble"); Text("\(notes)").monospacedDigit() }
                        .font(.system(size: rows.small)).foregroundStyle(isSelected ? model.foreground : Color(nsColor: model.theme.color(of: .note)))
                        .accessibilityLabel(notes == 1 ? "1 note" : "\(notes) notes")
                }
                if let mark = row.mark {
                    Text(mark.rawValue).font(.system(size: rows.small, weight: .bold, design: .monospaced))
                        // the theme's yellow is lost on the picked row's color
                        .foregroundStyle(isSelected ? model.foreground : color(of: mark))
                } else if row.holdsMark {
                    Circle().fill(color(of: .modified)).frame(width: 5, height: 5).padding(.trailing, 1)
                }
            }
            .padding(.leading, 6 + CGFloat(row.depth) * 14)
            .padding(.trailing, 10)
            .frame(height: rows.height)
            .background(isSelected ? (model.focused ? model.accent.opacity(0.35) : model.foreground.opacity(0.16))
                : hovered == row.path || row.path == model.shownPath ? model.foreground.opacity(0.07) : .clear)
            .opacity(row.isIgnored ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .contextMenu { menu(row) }
        .onHover { hovered = $0 ? row.path : hovered == row.path ? nil : hovered }
        .toolTip(FileTree.shown(row.path), isShown: model.toolTipsShown)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func menu(_ row: FileTree.Row) -> some View {
        FilesRowItems(model: model, path: row.path, isFolder: row.kind != .file, isDeleted: row.mark == .deleted)
        Divider()
        if let page = model.page, page.takesEdits {
            newItems(row)
            Group {
                Button("Cut") { page.hold(row.path, isCut: true) }
                Button("Copy") { page.hold(row.path, isCut: false) }
            }
            .disabled(row.mark == .deleted)
            paste(row)
            Group {
                Button("Duplicate") { page.duplicate(row.path) }
                Divider()
                Button("Rename…") { page.rename(row) }
                Button("Move to Trash") { page.trash(row) }
            }
            .disabled(row.mark == .deleted)
            Divider()
        }
        if isFolder(row) { Button("Show Only This Folder") { model.page?.narrow(to: row.path) } }
        if !model.tree.base.isEmpty { Button("Show the Whole Folder") { model.page?.narrow(to: "") } }
        if model.isGit { Button(model.showsIgnored ? "Hide Ignored Files" : "Show Ignored Files") { model.page?.toggleIgnored() } }
        refresh
    }

    // at a row it goes into that folder or beside that file, below the rows into the folder shown
    @ViewBuilder private func newItems(_ row: FileTree.Row?) -> some View {
        if let page = model.page {
            let folder = page.folder(at: row)
            Button("New File…") { page.make(isFolder: false, in: folder) }
            Button("New Folder…") { page.make(isFolder: true, in: folder) }
            Divider()
        }
    }

    private func paste(_ row: FileTree.Row?) -> some View {
        Button("Paste") { if let page = model.page { page.paste(into: page.folder(at: row)) } }
    }

    private var refresh: some View {
        Button("Refresh") {
            if let page = model.page, let store = page.store { HtmlOverlayRegistry.shared.reload(page.id, target: .current, store: store) }
        }
    }

    private func isFolder(_ row: FileTree.Row) -> Bool { row.kind == .folder && model.tree.filter.isEmpty }

    private func color(of mark: FileTreeListing.Mark) -> Color { model.color(of: mark) }
}

/// FilesFilter is the field over a Files page's list, whose rows it moves through as well.
struct FilesFilter: View {
    let model: FilesModel
    let prompt: String
    let text: String
    /// isShown is false for the field of a list another one covers, which must not take the keys.
    var isShown = true
    let change: (String) -> Void
    let move: (_ step: Int, _ repeated: Bool) -> Void
    @FocusState private var filtering: Bool

    var body: some View {
        TextField(prompt, text: Binding(get: { text }, set: { change($0) }))
            .textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(model.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.rule, lineWidth: 1))
            .focused($filtering)
            .onKeyPress(phases: [.down, .repeat]) { press in
                if let step = NativeTextFileList.step(press) {
                    move(step, press.phase == .repeat)
                    return .handled
                }
                guard press.phase == .down else { return .ignored }
                switch press.key {
                case .return: model.page?.focusText()
                case .tab: model.page?.focusTree()
                default: return .ignored
                }
                return .handled
            }
            .onKeyPress(.escape) { model.page?.closeFilter(); return .handled }
            .onExitCommand { model.page?.closeFilter() }
            .onChange(of: model.filterRequest) { if isShown, !GhosttySurfaceView.paletteOwnsFocus(in: NSApp.keyWindow) { filtering = true } }
            .onChange(of: filtering) { model.page?.filterFocused(filtering) }
    }
}

struct FilesMessage: View {
    let model: FilesModel

    var body: some View {
        if model.sizes.isShown { FilesLargest(model: model) } else if model.history.isShown { FilesCommit(model: model) } else { message }
    }

    private var message: some View {
        Text(model.message ?? "")
            .font(.system(size: 13))
            .multilineTextAlignment(.center)
            .foregroundStyle(model.foreground.opacity(0.6))
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(model.background)
            .accessibilityIdentifier("files.message")
    }
}

/// FilesModes switches between the files, the space they take and the commits, absent in a review. It stands over the list,
/// so nothing in it moves when the file's own controls change.
struct FilesModes: View {
    let model: FilesModel
    let foreground: Color
    /// showsNames is false in a narrow bar.
    let showsNames: Bool
    let toolTipsShown: Bool

    var body: some View {
        let showsSizes = model.sizes.isShown, showsHistory = model.history.isShown
        HStack(spacing: 0) {
            segment("Files", "folder", isOn: !showsSizes && !showsHistory, help: "Show the files") { model.page?.showFiles() }
            segment("Sizes", "chart.bar", isOn: showsSizes, help: "Show the space on disk (s)") { model.page?.setSizes(true) }
            segment("History", "clock", isOn: showsHistory, help: model.isGit ? "Show the commits (c)" : "Not a git repository") { model.page?.setHistory(true) }
                .disabled(!model.isGit)
        }
        .modifier(FilesSegmentGround(model: model))
    }

    private func segment(_ title: String, _ symbol: String, isOn: Bool, help: String, action: @escaping () -> Void) -> some View {
        FilesSegment(title: title, symbol: symbol, isOn: isOn, showsName: showsNames, foreground: foreground, help: help, toolTipsShown: toolTipsShown,
                     action: action)
    }
}

/// FilesSegment is one choice of a switch in a Files page's bar, FilesSegmentGround what its choices stand on.
struct FilesSegment: View {
    let title: String
    let symbol: String
    let isOn: Bool
    var showsName = true
    let foreground: Color
    let help: String
    let toolTipsShown: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11))
                if showsName { Text(title).fontWeight(isOn ? .semibold : .regular) }
            }
            .frame(height: 20)
            .padding(.horizontal, 8)
            .background(isOn ? foreground.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(FilesSegmentStyle(foreground: foreground, isOn: isOn))
        .focusable(false)
        .toolTip(help, isShown: toolTipsShown)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("files.\(title.lowercased())")
    }
}

struct FilesSegmentGround: ViewModifier {
    let model: FilesModel

    func body(content: Content) -> some View {
        content
            .padding(2)
            .background(Color.black.opacity(model.theme.syntax.isDark ? 0.26 : 0.09), in: RoundedRectangle(cornerRadius: 7))
            .fixedSize()
    }
}

private struct FilesSegmentStyle: ButtonStyle {
    let foreground: Color
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foreground.opacity(!isEnabled ? 0.3 : isOn ? 1 : configuration.isPressed ? 0.5 : 0.75))
            .pointer(.pointingHand)
    }
}

/// FilesDiffSwitch is between the picked file and what changed in it, absent outside git.
struct FilesDiffSwitch: View {
    let model: FilesModel
    let foreground: Color
    let toolTipsShown: Bool

    var body: some View {
        if model.isGit, !model.sizes.isShown, !model.history.isShown {
            NativeTextToggle(title: "Diff", symbol: "plusminus.circle", isOn: model.showsDiff,
                             help: model.showsDiff ? "Show the file (d)" : "Show changes \(model.base?.text ?? "") (d)",
                             foreground: foreground, toolTipsShown: toolTipsShown) { model.page?.setDiff(!model.showsDiff) }
                .disabled(model.isWriting)
                .accessibilityIdentifier("files.diff")
        }
    }
}

/// FilesComparison says in the page's bar what the shown diff compares with, and what it cannot show as lines.
struct FilesComparison: View {
    let model: FilesModel
    let foreground: Color
    /// showsBase is false in a narrow bar.
    let showsBase: Bool
    let toolTipsShown: Bool

    var body: some View {
        let ofCommit = model.history.isShown, parts = [model.changeNote, !ofCommit && (showsBase || model.changeNote == nil) ? model.base?.text : nil].compactMap { $0 }
        if model.isGit, model.showsDiff || ofCommit, !model.sizes.isShown, !parts.isEmpty {
            CappedTextLayout { Text(parts.joined(separator: " · ")).lineLimit(1).truncationMode(.middle) }
                .foregroundStyle(foreground.opacity(0.55))
                .toolTip(help, isShown: toolTipsShown)
                .accessibilityIdentifier("files.base")
        }
    }

    private var help: String {
        if model.history.isShown { return model.changeNote ?? "" }
        let base = model.base, commit = base?.commit?.prefix(8) ?? ""
        let compared = base?.main.map { "Compared with \(commit), where the branch left \($0)" } ?? (commit.isEmpty ? nil : "Compared with the last commit, \(commit)")
        return [model.changeNote, compared].compactMap { $0 }.joined(separator: "\n")
    }
}

/// FilesBranch names the shown branch in the page's bar: a menu that moves to another worktree of the repository, or shows
/// the commits of a branch. The sizes have neither.
struct FilesBranch: View {
    let model: FilesModel
    let foreground: Color
    /// showsName is false in a narrow bar, which keeps only the menu's symbol.
    let showsName: Bool
    let toolTipsShown: Bool

    var body: some View {
        if model.sizes.isShown {
            EmptyView()
        } else if hasMenu {
            Menu { items } label: { label }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .pointer(.pointingHand)
                // a menu shown once keeps its width, which cuts a longer branch
                .id(name)
                .toolTip("Branch: \(name)", isShown: toolTipsShown)
                .accessibilityLabel("Branch: \(name)")
                .accessibilityIdentifier("files.worktrees")
        } else if showsName, model.branch != nil {
            label
                .toolTip(name, isShown: toolTipsShown)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("files.branch")
        }
    }

    private var branches: [String] { model.page?.canShowHistory == true ? model.history.found?.branches ?? [] : [] }
    private var hasMenu: Bool { model.worktrees.count > 1 || !branches.isEmpty }

    @ViewBuilder private var items: some View {
        if model.worktrees.count > 1 {
            Section("Worktrees") {
                ForEach(model.worktrees, id: \.path) { worktree in
                    Toggle(isOn: Binding(get: { worktree.path == model.page?.root }, set: { _ in model.page?.show(worktree) })) {
                        Text(worktree.branch ?? "detached")
                        Text((worktree.path as NSString).abbreviatingWithTildeInPath)
                    }
                }
            }
        }
        if !branches.isEmpty {
            let own = branches.filter { $0.hasPrefix("refs/heads/") }, remote = branches.filter { !$0.hasPrefix("refs/heads/") }
            Section("Show the history of") { ForEach(own, id: \.self, content: branch) }
            if !remote.isEmpty { Section("Remote branches") { ForEach(remote, id: \.self, content: branch) } }
            Section { choice("All Branches", isOn: model.history.scope.all) { model.page?.showHistory(ofBranch: nil) } }
        }
    }

    private func branch(_ ref: String) -> some View {
        let scope = model.history.scope
        return choice(FolderHistory.branchName(ref), isOn: !scope.all && (scope.ref ?? model.branch.map { "refs/heads/" + $0 }) == ref) {
            model.page?.showHistory(ofBranch: ref)
        }
    }

    // ticked only while the commits show, since the files are always the checked out branch's
    private func choice(_ title: String, isOn: Bool, _ pick: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { model.history.isShown && isOn }, set: { _ in pick() }))
    }

    private var name: String {
        let scope = model.history.scope
        if model.history.isShown, scope.all { return "All Branches" }
        return model.history.isShown ? scope.ref.map(FolderHistory.branchName) ?? model.branch ?? "detached" : model.branch ?? "detached"
    }

    private var label: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 11))
            if showsName { CappedTextLayout { Text(name).lineLimit(1).truncationMode(.middle) } }
            if hasMenu { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }
        }
        .foregroundStyle(foreground.opacity(0.55))
        .contentShape(Rectangle())
    }
}
