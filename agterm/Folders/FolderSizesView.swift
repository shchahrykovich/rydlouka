import agtermCore
import SwiftUI

extension FolderBrowser {
    func countSizes() async {
        guard !isCounting else { return }
        isCounting = true
        defer { isCounting = false }
        let count = Task.detached(priority: .userInitiated) { [root] in FolderSizes.count(root) }
        let read = Task.detached(priority: .userInitiated) { [root] in FolderGit.ignored(in: root) }
        let next = await withTaskCancellationHandler { await count.value } onCancel: { count.cancel() }
        guard let next else { return }
        sizes = next
        if next.bytes(of: sizedFolder) == nil { sizedFolder = root }
        ignored = await read.value
    }
}

private extension FolderSizes.Item {
    /// Git's own files: without one of them the repository is broken.
    var isHistory: Bool { path.hasSuffix("/.git") || path.contains("/.git/") }
}

private extension Int {
    var diskSize: String { formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

struct FolderSizesList: View {
    let browser: FolderBrowser
    let chromeText: Color

    private struct Line: Identifiable {
        let item: FolderSizes.Item
        let level: Int
        let isIgnored: Bool
        var id: String { item.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let sizes = browser.sizes {
                        ForEach(lines(of: browser.root, level: 0, isIgnored: false, sizes)) { row($0, total: sizes.total) }
                    } else {
                        Text("Counting…").opacity(0.5).padding(8)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            if let sizes = browser.sizes {
                FolderListFooter {
                    Text("\(sizes.isPartial ? "At least " : "")\(sizes.total.diskSize) · \(sizes.countedAt.formatted(date: .omitted, time: .shortened))")
                        .opacity(0.6)
                        .help("Space on disk, counted at \(sizes.countedAt.formatted(date: .omitted, time: .shortened)). It is not counted again by itself.")
                    Spacer(minLength: 4)
                    Button(browser.isCounting ? "Counting…" : "Count Again") { Task { await browser.countSizes() } }
                        .buttonStyle(.plain)
                        .disabled(browser.isCounting)
                        .opacity(browser.isCounting ? 0.5 : 0.85)
                }
            }
        }
        .task { if browser.sizes == nil { await browser.countSizes() } }
        .accessibilityIdentifier("folder-sizes")
    }

    private func lines(of folder: String, level: Int, isIgnored: Bool, _ sizes: FolderSizes) -> [Line] {
        sizes.items(in: folder).flatMap { item -> [Line] in
            let isIgnored = isIgnored || (item.count == 1 && browser.ignored.contains(item.path))
            let inside = item.isDirectory && browser.openSizes.contains(item.path) ? lines(of: item.path, level: level + 1, isIgnored: isIgnored, sizes) : []
            return [Line(item: item, level: level, isIgnored: isIgnored)] + inside
        }
    }

    private func row(_ line: Line, total: Int) -> some View {
        let item = line.item
        let isOpen = browser.openSizes.contains(item.path)
        let isSelected = item.isDirectory && browser.sizedFolder == item.path
        return Button { choose(item) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(isOpen ? 90 : 0))
                        .opacity(item.isDirectory ? 0.5 : 0).frame(width: 10)
                    Text(verbatim: item.count > 1 ? "\(item.count) smaller files" : item.name).truncationMode(.middle)
                    if let note = note(line) { Text(note).font(.system(size: 11)).opacity(0.6) }
                    Spacer(minLength: 6)
                    Text(item.bytes.diskSize).monospacedDigit().opacity(0.75).fixedSize()
                }
                .lineLimit(1)
                GeometryReader { space in
                    let share = total > 0 ? CGFloat(item.bytes) / CGFloat(total) : 0
                    Capsule().fill(chromeText.opacity(line.isIgnored ? 0.18 : 0.32)).frame(width: max(2, space.size.width * share))
                }
                .frame(height: 3)
                .padding(.leading, 15)
            }
            .opacity(line.isIgnored ? 0.65 : 0.9)
            .padding(.leading, 6 + CGFloat(line.level) * 14)
            .padding(.trailing, 8)
            .frame(height: 34)
            .background(FolderRowBackground(chromeText: chromeText, isSelected: isSelected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { if item.count == 1, !item.isHistory { FolderFileMenu(path: item.path, isDirectory: item.isDirectory, browser: browser) } }
        .accessibilityIdentifier("folder-size")
    }

    private func note(_ line: Line) -> String? {
        if line.item.name == ".git" { return "history" }
        return line.isIgnored && browser.ignored.contains(line.item.path) ? "not in git" : nil
    }

    private func choose(_ item: FolderSizes.Item) {
        guard item.isDirectory else { return browser.sizedFolder = item.count > 1 ? item.path : (item.path as NSString).deletingLastPathComponent }
        // the first click shows the folder, the next ones fold it
        if browser.sizedFolder == item.path || !browser.openSizes.contains(item.path) {
            if browser.openSizes.remove(item.path) == nil { browser.openSizes.insert(item.path) }
        }
        browser.sizedFolder = item.path
    }
}

/// The largest files under the chosen folder.
struct FolderLargestFiles: View {
    let browser: FolderBrowser
    let chromeText: Color
    let onShow: (String) -> Void

    var body: some View {
        if let sizes = browser.sizes {
            let files = sizes.largest(under: browser.sizedFolder)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Largest files in \((browser.sizedFolder as NSString).lastPathComponent)").font(.system(size: 15, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if browser.sizedFolder != browser.root { Button("Whole Folder") { browser.sizedFolder = browser.root }.controlSize(.small) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    ForEach(files) { file in
                        Button { onShow(file.path) } label: {
                            HStack(spacing: 12) {
                                Text(file.bytes.diskSize).monospacedDigit().opacity(0.75).frame(width: 76, alignment: .trailing)
                                FolderNameLine(path: String(file.path.dropFirst(browser.sizedFolder.count + 1)))
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 27)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { if !file.isHistory { FolderFileMenu(path: file.path, isDirectory: false, browser: browser) } }
                        .accessibilityIdentifier("folder-largest")
                    }
                    if files.isEmpty { Text("No files here").opacity(0.5).padding(10) }
                }
                .padding(16)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
