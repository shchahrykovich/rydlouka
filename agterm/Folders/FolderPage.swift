import agtermCore
import SwiftUI

/// A folder of a workspace: its files on the left, one of them on the right. It only shows them; the window's title
/// names the folder and the tree marks the file.
struct FolderPage: View {
    let browser: FolderBrowser
    let chromeText: Color
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            FolderTree(browser: browser, chromeText: chromeText)
                .frame(width: 248)
            Rectangle().fill(chromeText.opacity(0.1)).frame(width: 1)
            Group {
                if let file = browser.selected {
                    FolderFileView(file: file, root: browser.root, revision: browser.revision,
                                   theme: HtmlOverlayRegistry.shared.theme(backgroundColor: nil),
                                   onShow: { browser.show($0) }, onClose: onClose)
                } else {
                    Text(hint).opacity(0.5)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.system(size: 13))
        .task(id: browser.root) { await browser.watch() }
    }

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
