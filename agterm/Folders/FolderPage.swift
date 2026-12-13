import agtermCore
import SwiftUI

/// A folder of a workspace: its files on the left, one of them on the right. The window's title
/// names the folder and the tree marks the file.
struct FolderPage: View {
    let browser: FolderBrowser
    let store: AppStore
    let chromeText: Color
    let pageStyle: PageStyle
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            FolderTree(browser: browser, chromeText: chromeText)
                .frame(width: store.folderListWidth)
            ColumnDivider(color: chromeText.opacity(0.1), space: .named(Self.space)) {
                store.folderListWidth = AppStore.clampSidebarWidth(Double($0))
            } onEnd: {
                store.save()
            }
            // the divider's handle reaches over the file
            .zIndex(1)
            Group {
                if let file = browser.selected {
                    FolderFileView(file: file, root: browser.root, revision: browser.revision,
                                   theme: HtmlOverlayRegistry.shared.theme(backgroundColor: nil, style: pageStyle),
                                   onShow: { browser.show($0) }, onClose: onClose)
                } else {
                    Text(hint).opacity(0.5)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.system(size: 13))
        .coordinateSpace(.named(Self.space))
        .task(id: browser.root) { await browser.watch() }
    }

    private static let space = "folder-page"

    private var hint: String {
        guard browser.isRead else { return "" }
        if browser.rows.isEmpty { return FileManager.default.fileExists(atPath: browser.root) ? "This folder is empty" : "This folder is not on disk" }
        return "Choose a file"
    }
}

private struct FolderTree: View {
    let browser: FolderBrowser
    let chromeText: Color

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(browser.rows) { row in
                        FolderTreeRow(row: row, isOpen: browser.expanded.contains(row.id), isSelected: browser.selected == row.id,
                                      chromeText: chromeText) {
                            if row.entry.isDirectory { browser.toggle(row.id) } else { browser.show(row.id) }
                        }
                        .contextMenu { menu(for: row.entry) }
                    }
                }
                .padding(8)
            }
            .onChange(of: browser.selected, initial: true) { _, selected in
                if let selected { scroll.scrollTo(selected) }
            }
        }
        .accessibilityIdentifier("folder-tree")
    }

    @ViewBuilder private func menu(for entry: FolderEntry) -> some View {
        let file = URL(fileURLWithPath: entry.path, isDirectory: entry.isDirectory)
        if !entry.isDirectory {
            Button("Open in Default App") { if !NSWorkspace.shared.open(file) { NSSound.beep() } }
        }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        Divider()
        Button("Move to Trash", role: .destructive) { trash(entry) }
    }

    private func trash(_ entry: FolderEntry) {
        do {
            try browser.trash(entry.path)
        } catch {
            let alert = NSAlert(error: error)
            if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }
}

private struct FolderTreeRow: View {
    let row: FolderBrowser.Row
    let isOpen: Bool
    let isSelected: Bool
    let chromeText: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .opacity(row.entry.isDirectory ? 0.65 : 0)
                    .frame(width: 10)
                Image(systemName: row.entry.isDirectory ? "folder" : "doc")
                    .font(.system(size: 12))
                    .opacity(0.85)
                    .frame(width: 16)
                Text(row.entry.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, 8 + CGFloat(row.level) * 14)
            .padding(.trailing, 8)
            .frame(height: 25)
            .background(RoundedRectangle(cornerRadius: 5).fill(isSelected ? chromeText.opacity(0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.entry.name)
        .accessibilityValue(row.entry.isDirectory ? (isOpen ? "Open" : "Closed") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("folder-tree-row")
    }
}
