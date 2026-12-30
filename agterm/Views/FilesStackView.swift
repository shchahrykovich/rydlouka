import SwiftUI
import agtermCore

/// FilesHistorySwitch is between the lines of one file of a commit and those of all its files.
struct FilesHistorySwitch: View {
    let model: FilesModel
    let foreground: Color
    let toolTipsShown: Bool

    var body: some View {
        if model.history.isShown {
            let isLimited = model.history.scope.file != nil, showsAll = model.history.stacks
            HStack(spacing: 0) {
                FilesSegment(title: "One file", symbol: "sidebar.left", isOn: !showsAll, foreground: foreground,
                             help: "Show the files beside the lines of one (a)", toolTipsShown: toolTipsShown) { model.page?.setAllFiles(false) }
                FilesSegment(title: "All files", symbol: "rectangle.grid.1x2", isOn: showsAll, foreground: foreground,
                             help: isLimited ? "This is the history of one file" : "Show the files one under another (a)", toolTipsShown: toolTipsShown) {
                    model.page?.setAllFiles(true)
                }
            }
            .disabled(isLimited)
            .modifier(FilesSegmentGround(model: model))
        }
    }
}

/// FilesStackBar stands over a commit's files shown one under another: what they are, the list to jump to one, and the
/// button that folds them all.
struct FilesStackBar: View {
    let model: FilesModel
    let change: FolderChange
    let files: AnyView
    @State private var showsFiles = false

    var body: some View {
        let count = change.files.count
        HStack(spacing: 10) {
            if count > 1 {
                Button { showsFiles.toggle() } label: {
                    HStack(spacing: 5) {
                        Text("\(count) files").fontWeight(.semibold)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .pointer(.pointingHand)
                .toolTip("Go to a file", isShown: model.toolTipsShown)
                .accessibilityIdentifier("files.stack.files")
                .popover(isPresented: $showsFiles, arrowEdge: .bottom) {
                    files
                        .font(.system(size: 12))
                        .foregroundStyle(model.foreground)
                        .frame(width: 400)
                        .background(model.background)
                        .environment(\.colorScheme, model.theme.syntax.isDark ? .dark : .light)
                }
                .onChange(of: model.history.file) { showsFiles = false }
            } else {
                Text("1 file").fontWeight(.semibold)
            }
            FilesLineCounts(model: model, added: change.total(\.added), removed: change.total(\.removed))
            Spacer(minLength: 6)
            if count > 1, let stack = model.history.stack {
                let isFolded = stack.isAllFolded
                Button(isFolded ? "Expand all" : "Collapse all") { model.text?.foldAll(!isFolded) }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .pointer(.pointingHand)
                    .accessibilityIdentifier("files.stack.fold")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 29)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files.stack")
    }
}

/// FilesStackHeader names one file of a stack over its lines, and says in their place why there are none.
struct FilesStackHeader: View {
    let model: FilesModel
    let stack: NativeFileStack
    let path: String

    var body: some View {
        if let item = stack.item(path) {
            let isFolded = stack.isFolded(item)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button { act { $0.fold(path) } } label: { name(item.file, isFolded: isFolded) }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .pointer(.pointingHand)
                        .toolTip(FileTree.shown(item.file.from.map { "\($0) → \(path)" } ?? path), isShown: model.toolTipsShown)
                        .accessibilityLabel("\(path), \(isFolded ? "folded" : "open")")
                        .accessibilityIdentifier("files.stack.file")
                    menu
                }
                .padding(.horizontal, 12)
                .frame(height: NativeStackLayout.header)
                if !isFolded, let note = Self.note(of: item) {
                    HStack(spacing: 10) {
                        Text(verbatim: FileTree.shown(note)).foregroundStyle(model.foreground.opacity(0.7)).lineLimit(1).truncationMode(.middle)
                        if stack.loading.contains(path) { ProgressView().controlSize(.small) } else { action(item) }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: NativeStackLayout.note)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(model.foreground)
            .environment(\.colorScheme, model.theme.syntax.isDark ? .dark : .light)
            .environment(\.showsPointer, model.takesPointer)
        }
    }

    /// note stands in the place of the lines, nil for a file that shows them.
    static func note(of item: NativeFileStack.Item) -> String? {
        func lines(_ count: Int?) -> String { count.map { $0 == 1 ? ", 1 line" : ", \($0.formatted()) lines" } ?? "" }
        return switch item.wait {
        case .deleted(let count): "File deleted" + lines(count)
        case .renamed: "Renamed from \(item.file.from ?? "another name"), no changed lines"
        case .picture: "Image, no lines to show"
        case .large(let count): "Large change" + lines(count)
        case .rest(let count): "Not read yet" + lines(count)
        case nil: item.note
        }
    }

    private func act(_ action: (NativeTextPage) -> Void) {
        guard let text = model.text, text.stack === stack else { return }
        text.textView.body.onUserInput?()
        action(text)
    }

    private func name(_ file: FolderChange.File, isFolded: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).rotationEffect(.degrees(isFolded ? 0 : 90)).frame(width: 12)
            Text(verbatim: FileTree.shown((path as NSString).lastPathComponent)).fontWeight(.semibold).strikethrough(file.mark == .deleted).layoutPriority(1)
            Text(verbatim: FileTree.shown(FileTree.parent(of: path))).foregroundStyle(model.foreground.opacity(0.6)).truncationMode(.head)
            Spacer(minLength: 6)
            FilesLineCounts(model: model, added: file.added, removed: file.removed)
            Text(file.mark.rawValue).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(model.color(of: file.mark))
        }
        .lineLimit(1)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func action(_ item: NativeFileStack.Item) -> some View {
        if item.wait?.isShowable == true {
            Button("Show") { model.page?.showLines(of: path) }.controlSize(.small).focusable(false)
        } else if item.wait == .picture, model.page?.isGone(path) == false {
            Button("Open file") { model.page?.leaveHistory(for: path) }.controlSize(.small).focusable(false)
        }
    }

    private var menu: some View {
        Menu {
            Button("Show Only This File") { model.page?.showAlone(path) }
            FilesRowItems(model: model, path: path, isFolder: false, isDeleted: model.page?.isGone(path) == true)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 11)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointer(.pointingHand)
        .accessibilityLabel("Actions for \(path)")
    }
}
