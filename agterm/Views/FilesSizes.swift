import AppKit
import agtermCore
import SwiftUI

/// FilesSizes is what a Files page's Sizes switch shows: the folders by the space they take on disk, and beside them the
/// largest files of the chosen one.
@MainActor
@Observable
final class FilesSizes {
    var isShown = false
    var counted: FolderSized?
    var open: Set<String> = []
    /// folder is the chosen one, the empty path for the root.
    var folder = ""
    var isCounting = false
    /// problem says why the space could not be counted or a file not shown.
    var problem: String?
    @ObservationIgnored var counting: Task<Void, Never>?
    @ObservationIgnored var reading: Task<Void, Never>?

    func stop() {
        counting?.cancel()
        reading?.cancel()
    }
}

extension FilesPage {
    /// hasSizes is false in a review, which shows copies of files.
    var hasSizes: Bool { overlay.source.reviewID == nil }

    func setSizes(_ on: Bool) {
        guard hasSizes, on != model.sizes.isShown else { return }
        if on, shown?.holdsFocus == true || filesView.filterFocused { focusTree() }
        model.sizes.isShown = on
        filesView.showsSizes = on
        if on {
            // leaving the sizes shows the files, not their changes
            setDiff(false)
            model.showsDiff = false
        }
        reportTree()
        if on, model.sizes.counted == nil { countSizes() }
    }

    /// countSizes counts the folder; the numbers shown stay until the new ones are there.
    func countSizes() {
        let sizes = model.sizes
        guard isOpened, !sizes.isCounting else { return }
        sizes.isCounting = true
        sizes.problem = nil
        let (open, folder) = (sizes.open, sizes.folder)
        sizes.counting = Task { [weak self, ask, root] in
            let answer = await ask(.sizes(root: root, .init(open: open, folder: folder, again: true)))
            guard let self, !Task.isCancelled, !closed else { return }
            sizes.isCounting = false
            sizes.reading?.cancel()
            take(answer)
            if (open, folder) != (sizes.open, sizes.folder) { readSizes() }
        }
    }

    private func readSizes() {
        let sizes = model.sizes
        sizes.reading?.cancel()
        sizes.reading = Task { [weak self, ask, root] in
            let answer = await ask(.sizes(root: root, .init(open: sizes.open, folder: sizes.folder, again: false)))
            guard let self, !Task.isCancelled, !closed else { return }
            take(answer)
        }
    }

    private func take(_ answer: FolderAnswer) {
        guard case .sized(let counted) = answer else {
            return model.sizes.problem = if case .failed(let reason) = answer { reason } else { OverlayHtmlError.folderUnread }
        }
        model.sizes.counted = counted
        model.sizes.folder = counted.folder
    }

    /// forgetSizes drops what was counted, for another worktree.
    func forgetSizes() {
        let isShown = model.sizes.isShown
        model.sizes.stop()
        model.sizes = FilesSizes()
        model.sizes.isShown = isShown
    }

    func choose(_ item: FolderSized.Item) {
        let sizes = model.sizes
        filesView.onUserInput?()
        focusTree()
        sizes.problem = nil
        if item.isDirectory {
            // the first click shows the folder, the next ones fold it
            if sizes.folder == item.path || !sizes.open.contains(item.path), sizes.open.remove(item.path) == nil { sizes.open.insert(item.path) }
        } else if item.count == 1 {
            return showSized(item.path)
        }
        sizes.folder = item.path
        readSizes()
    }

    func chooseWholeFolder() {
        model.sizes.folder = ""
        readSizes()
    }

    /// showSized leaves the sizes for the file at `path`.
    func showSized(_ path: String) {
        let sizes = model.sizes
        Task { [weak self] in
            let refusal = await self?.go(to: path, byUser: true)
            guard let self, sizes === model.sizes, sizes.isShown, refusal != OverlayHtmlError.folderMoved else { return }
            if let refusal { sizes.problem = refusal } else { setSizes(false) }
        }
    }

    /// sizes is `setSizes` for a command, answered at once: the count goes on.
    func sizes(_ mode: ControlToggleMode) async -> Result<Bool, FolderPageFailure> {
        guard hasSizes else { return .failure(.init(message: OverlayHtmlError.noSizes)) }
        if !isOpened { await finishReading() }
        guard !closed, isOpened else { return .failure(.init(message: OverlayHtmlError.folderMoved)) }
        let on = mode.desiredValue(current: model.sizes.isShown)
        setSizes(on)
        return .success(on)
    }
}

private extension FolderSized.Item {
    var size: String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

/// FilesSizesList stands in the place of the tree.
struct FilesSizesList: View {
    let model: FilesModel
    @State private var hovered: String?

    var body: some View {
        let sizes = model.sizes
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let counted = sizes.counted {
                        ForEach(counted.lines(open: sizes.open)) { line($0, total: counted.total) }
                    } else {
                        Text(sizes.problem ?? "Counting…").foregroundStyle(model.foreground.opacity(0.6)).padding(10)
                    }
                }
                .padding(.vertical, 6)
            }
            footer
        }
        .accessibilityIdentifier("files.sizes.list")
    }

    private var footer: some View {
        let sizes = model.sizes
        return HStack(spacing: 6) {
            if let counted = sizes.counted {
                let time = counted.countedAt.formatted(date: .omitted, time: .shortened)
                Text(sizes.problem ?? "\(counted.isPartial ? "At least " : "")\(counted.total.formatted(.byteCount(style: .file, spellsOutZero: false))) · \(time)")
                    .toolTip(counted.isPartial ? "Space on disk, counted at \(time). Some folders cannot be read." : "Space on disk, counted at \(time)",
                             isShown: model.toolTipsShown)
            }
            Spacer(minLength: 4)
            Button { model.page?.countSizes() } label: {
                Image(systemName: "arrow.clockwise")
                    .opacity(sizes.isCounting ? 0 : 1)
                    .overlay { if sizes.isCounting { ProgressView().controlSize(.mini) } }
                    .frame(width: 18, height: 16)
                    .contentShape(Rectangle())
            }
                .buttonStyle(.plain)
                .accessibilityLabel(sizes.isCounting ? "Counting" : "Count again")
                .toolTip(sizes.isCounting ? "Counting the space on disk" : "Count again", isShown: model.toolTipsShown)
                .focusable(false)
                .pointer(.pointingHand)
                .disabled(sizes.isCounting)
                .fixedSize()
                .accessibilityIdentifier("files.sizes.count")
        }
        .font(.system(size: 11))
        .foregroundStyle(model.foreground.opacity(0.6))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .overlay(alignment: .top) { Rectangle().fill(model.rule).frame(height: 1) }
    }

    private func line(_ line: FolderSized.Line, total: Int) -> some View {
        let item = line.item, isSelected = item.isDirectory && model.sizes.folder == item.path
        return Button { model.page?.choose(item) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(line.isOpen ? 90 : 0))
                        .foregroundStyle(model.foreground.opacity(0.6))
                        .opacity(item.isDirectory ? 1 : 0)
                        .frame(width: 10)
                    Text(verbatim: item.count > 1 ? "\(item.count) smaller files" : item.name).truncationMode(.middle)
                    if let note = item.name == ".git" ? "history" : item.isIgnored ? "not in git" : nil {
                        Text(note).font(.system(size: 11)).foregroundStyle(model.foreground.opacity(0.6))
                    }
                    Spacer(minLength: 6)
                    Text(item.size).monospacedDigit().foregroundStyle(model.foreground.opacity(0.75)).fixedSize()
                }
                .lineLimit(1)
                GeometryReader { space in
                    let share = total > 0 ? CGFloat(item.bytes) / CGFloat(total) : 0
                    Capsule().fill(model.foreground.opacity(0.32)).frame(width: max(2, space.size.width * share))
                }
                .frame(height: 3)
                .padding(.leading, 15)
            }
            .opacity(line.isIgnored ? 0.6 : 1)
            .padding(.leading, 6 + CGFloat(line.depth) * 14)
            .padding(.trailing, 10)
            .frame(height: 32)
            .background(isSelected ? (model.focused ? model.accent.opacity(0.35) : model.foreground.opacity(0.16))
                : hovered == line.id ? model.foreground.opacity(0.07) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .contextMenu { FilesFinderItem(model: model, path: item.path) }
        .onHover { hovered = $0 ? line.id : hovered == line.id ? nil : hovered }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// FilesLargest stands in the place of the file: the largest files of the chosen folder.
struct FilesLargest: View {
    let model: FilesModel
    @State private var hovered: String?

    var body: some View {
        ScrollView {
            if let counted = model.sizes.counted {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Largest files in \(name(of: counted.folder))").font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if !counted.folder.isEmpty { Button("Whole Folder") { model.page?.chooseWholeFolder() }.controlSize(.small).focusable(false) }
                    }
                    .frame(height: 24)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                    ForEach(counted.largest) { file in line(file, in: counted.folder) }
                    if counted.largest.isEmpty { Text("No files here").foregroundStyle(model.foreground.opacity(0.6)).padding(10) }
                }
                .padding(14)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(model.foreground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(model.background)
        .environment(\.showsPointer, model.takesPointer)
        .accessibilityIdentifier("files.sizes.largest")
    }

    private func name(of folder: String) -> String {
        ((folder.isEmpty ? model.page?.root ?? "" : folder) as NSString).lastPathComponent
    }

    private func line(_ file: FolderSized.Item, in folder: String) -> some View {
        let inside = folder.isEmpty ? file.path : String(file.path.dropFirst(folder.count + 1))
        return Button { model.page?.showSized(file.path) } label: {
            HStack(spacing: 12) {
                Text(file.size).monospacedDigit().foregroundStyle(model.foreground.opacity(0.75)).frame(width: 76, alignment: .trailing)
                HStack(spacing: 6) {
                    Text(verbatim: file.name).layoutPriority(1)
                    Text(verbatim: (inside as NSString).deletingLastPathComponent).foregroundStyle(model.foreground.opacity(0.5)).truncationMode(.head)
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 25)
            .background(hovered == file.id ? model.foreground.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .contextMenu { FilesFinderItem(model: model, path: file.path) }
        .onHover { hovered = $0 ? file.id : hovered == file.id ? nil : hovered }
        .toolTip(inside, isShown: model.toolTipsShown)
    }
}

/// FilesFinderItem is absent for a folder on another machine.
private struct FilesFinderItem: View {
    let model: FilesModel
    let path: String

    var body: some View {
        if let page = model.page, page.replica == nil, page.overlay.replicaOf == nil {
            Button("Show in Finder") { HtmlOverlayRegistry.shared.sharing.reveal(URL(fileURLWithPath: page.root + "/" + path)) }
        }
    }
}
