import agtermCore
import SwiftUI

/// A folder of a workspace: its files, its changes or its sizes on the left, and what is chosen there on the right.
/// The window's title names the folder and the file.
struct FolderPage: View {
    let folder: WorkspaceFolder
    let store: AppStore
    let chromeText: Color
    let pageStyle: PageStyle
    let onClose: () -> Void

    private var browser: FolderBrowser { .of(folder) }
    private var list: FolderList { store.folderList(of: folder.id) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Picker("Show", selection: Binding { list } set: { choose($0) }) {
                    ForEach(FolderList.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .accessibilityIdentifier("folder-list-picker")
                if list != .sizes {
                    FolderSearchField(browser: browser, prompt: list == .files ? "Find a file" : "Find a changed file", chromeText: chromeText)
                }
                switch list {
                case .files: FolderTree(browser: browser, chromeText: chromeText)
                case .changes: FolderChangesList(browser: browser, chromeText: chromeText)
                case .sizes: FolderSizesList(browser: browser, chromeText: chromeText)
                }
            }
            .frame(width: store.folderListWidth)
            ColumnDivider(color: chromeText.opacity(0.1), space: .named(Self.space)) {
                store.folderListWidth = AppStore.clampSidebarWidth(Double($0))
            } onEnd: {
                store.save()
            }
            // the divider's handle reaches over the file
            .zIndex(1)
            Group {
                switch list {
                case .files: file
                case .changes:
                    FolderChangeView(browser: browser, folder: folder, store: store, theme: theme, onShow: show, onClose: onClose)
                case .sizes: FolderLargestFiles(browser: browser, chromeText: chromeText, onShow: show)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.system(size: 13))
        .coordinateSpace(.named(Self.space))
        .task { await browser.watch() }
        .onDisappear { browser.leaveEditor() }
    }

    private static let space = "folder-page"

    private struct Version: Hashable {
        let file: String?
        let revision: Int
    }

    private var theme: HtmlOverlayTheme { HtmlOverlayRegistry.shared.theme(backgroundColor: nil, style: pageStyle) }

    @ViewBuilder private var file: some View {
        if let file = browser.selected {
            ZStack {
                // stays under the editor, so it keeps its place
                FolderFileView(file: file, root: browser.root, revision: browser.revision, theme: theme,
                               onShow: { browser.show($0) }, onClose: onClose, onPlace: { browser.readPlace = $0 })
                    .opacity(browser.editor == nil ? 1 : 0)
                if let editor = browser.editor {
                    FolderEditorView(editor: editor, theme: theme, onClose: onClose).id(ObjectIdentifier(editor))
                }
            }
            .task(id: Version(file: file, revision: browser.revision)) { await browser.checkEditable() }
        } else {
            Text(hint).opacity(0.5)
        }
    }

    private var hint: String {
        guard browser.isRead else { return "" }
        if browser.rows.isEmpty, browser.hiddenCount == 0 {
            return FileManager.default.fileExists(atPath: browser.root) ? "This folder is empty" : "This folder is not on disk"
        }
        return "Choose a file"
    }

    private func choose(_ list: FolderList) {
        guard browser.leaveEditor() else { return NSSound.beep() }
        browser.query = ""
        store.setFolderList(list, of: folder.id)
    }

    private func show(_ file: String) {
        browser.show(file)
        choose(.files)
    }
}

extension Int {
    func of(_ noun: String) -> String { "\(self) \(noun)\(self == 1 ? "" : "s")" }
}

extension AppStore {
    var shownBrowser: FolderBrowser? { shownFolderID.flatMap { folder(withID: $0)?.folder }.map(FolderBrowser.of) }

    /// What is chosen in the shown folder, by its path inside: the folders in front of it and its name.
    var shownFolderPath: (folder: String, name: String)? {
        guard let id = shownFolderID, let browser = shownBrowser else { return nil }
        let (path, root): (String?, String) = switch folderList(of: id) {
        case .files: (browser.selected, browser.root)
        case .changes: (browser.shownChange?.change.path, browser.shownChange?.work?.path ?? browser.root)
        case .sizes: (browser.sizedFolder, browser.root)
        }
        guard let path, path != root, FolderRows.holds(root, path) else { return nil }
        let parts = path.dropFirst(root.count + 1).split(separator: "/")
        return (parts.dropLast().reduce("/ ") { "\($0)\($1) / " }, String(parts.last ?? ""))
    }
}

struct FolderSearchField: View {
    @Bindable var browser: FolderBrowser
    let prompt: String
    let chromeText: Color
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).opacity(0.5).accessibilityHidden(true)
            TextField(prompt, text: $browser.query)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onKeyPress(.escape) {
                    guard !browser.query.isEmpty else { return .ignored }
                    browser.query = ""
                    return .handled
                }
                .accessibilityIdentifier("folder-search")
            if !browser.query.isEmpty {
                Button { browser.query = "" } label: { Image(systemName: "xmark.circle.fill").opacity(0.5) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).fill(chromeText.opacity(0.06)))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .onChange(of: browser.searchRequests) { isFocused = true }
    }
}

/// The line under a list of the folder view.
struct FolderListFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            PageLine()
            HStack(spacing: 8) { content }
                .font(.system(size: 12))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        }
    }
}

struct FolderRowBackground: View {
    let chromeText: Color
    let isSelected: Bool
    /// The row stands for a folder that holds the chosen file.
    var holdsSelected = false

    var body: some View {
        RoundedRectangle(cornerRadius: 5).fill(chromeText.opacity(isSelected ? 0.12 : holdsSelected ? 0.06 : 0))
    }
}

/// What a right click on a file or a folder on disk offers.
struct FolderFileMenu: View {
    let path: String
    let isDirectory: Bool
    let browser: FolderBrowser

    var body: some View {
        FolderOpenMenu(path: path, isDirectory: isDirectory)
        Divider()
        Button("Move to Trash", role: .destructive) {
            do {
                try browser.trash(path)
            } catch {
                let alert = NSAlert(error: error)
                if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
            }
        }
    }
}

/// Opens a file in its app, or a folder in the app chosen in Settings, and shows either in Finder.
struct FolderOpenMenu: View {
    let path: String
    let isDirectory: Bool

    var body: some View {
        let file = URL(fileURLWithPath: path, isDirectory: isDirectory)
        if isDirectory {
            Button("Open in \(FolderOpener.chosenName)") {
                Task {
                    do { try await FolderOpener.open(path) } catch { await present(NSAlert(error: error)) }
                }
            }
        } else {
            Button("Open in Default App") { if !NSWorkspace.shared.open(file) { NSSound.beep() } }
        }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }
}

/// A sheet on the key window, or an alert by itself when there is none.
@MainActor @discardableResult
private func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
    if let window = NSApp.keyWindow { await alert.beginSheetModal(for: window) } else { alert.runModal() }
}

/// What a right click in the tree offers first: an empty file or folder in `directory`, named in a sheet.
struct FolderNewMenu: View {
    let directory: String
    let browser: FolderBrowser

    var body: some View {
        Button("New File…") { make(.file) }
        Button("New Folder…") { make(.folder) }
    }

    private func make(_ item: FolderItem) {
        Task {
            var name = ""
            while let typed = await ask(item, name: name) {
                do {
                    return try browser.make(item, named: typed, in: directory)
                } catch {
                    name = typed
                    await present(NSAlert(error: error))
                }
            }
        }
    }

    private func ask(_ item: FolderItem, name: String) async -> String? {
        let alert = NSAlert()
        alert.messageText = item == .file ? "New File" : "New Folder"
        alert.informativeText = "In \((directory as NSString).lastPathComponent)"
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Name"
        field.stringValue = name
        field.setAccessibilityIdentifier("folder-new-name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return await present(alert) == .alertFirstButtonReturn ? field.stringValue : nil
    }
}

private struct FolderTree: View {
    let browser: FolderBrowser
    let chromeText: Color

    var body: some View {
        if browser.isSearching { matches } else { tree }
    }

    private var tree: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(browser.rows) { row in
                            FolderTreeRow(row: row, isOpen: browser.expanded.contains(row.id), isSelected: browser.selected == row.id,
                                          holdsSelected: row.entry.isDirectory && FolderRows.holds(row.id, browser.selected), chromeText: chromeText) {
                                if row.entry.isDirectory { browser.toggle(row.id) } else { browser.show(row.id) }
                            }
                            .contextMenu {
                                FolderNewMenu(directory: row.entry.isDirectory ? row.id : (row.id as NSString).deletingLastPathComponent, browser: browser)
                                Divider()
                                FolderFileMenu(path: row.id, isDirectory: row.entry.isDirectory, browser: browser)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .contextMenu {
                    FolderNewMenu(directory: browser.root, browser: browser)
                    Divider()
                    FolderOpenMenu(path: browser.root, isDirectory: true)
                }
                .onChange(of: browser.selected, initial: true) { _, selected in
                    if let selected { scroll.scrollTo(selected) }
                }
                .onChange(of: browser.made) { _, made in
                    if let made { scroll.scrollTo(made) }
                }
            }
            .accessibilityIdentifier("folder-tree")
            if browser.hiddenCount > 0 {
                FolderListFooter {
                    Button(browser.showsHidden ? "Hide hidden items" : "Show \(browser.hiddenCount.of("hidden item"))") { browser.showsHidden.toggle() }
                        .buttonStyle(.plain)
                        .opacity(0.6)
                        .accessibilityIdentifier("folder-hidden")
                }
            }
        }
    }

    private var matches: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let found = browser.found {
                    ForEach(found, id: \.self) { file in
                        let path = browser.root + "/" + file
                        Button { browser.show(path) } label: {
                            FolderNameLine(path: file)
                                .padding(.horizontal, 10)
                                .frame(height: 25)
                                .background(FolderRowBackground(chromeText: chromeText, isSelected: browser.selected == path))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            FolderNewMenu(directory: (path as NSString).deletingLastPathComponent, browser: browser)
                            Divider()
                            FolderFileMenu(path: path, isDirectory: false, browser: browser)
                        }
                        .accessibilityIdentifier("folder-match")
                    }
                    if found.isEmpty { Text("No file has this name").opacity(0.5).padding(10) }
                    if found.count == FolderFind.limit { Text("Only the first \(found.count) are shown").opacity(0.5).padding(10) }
                }
            }
            .padding(.horizontal, 8)
        }
    }
}

/// A file by its name, with the folders it is in after it.
struct FolderNameLine: View {
    let path: String

    var body: some View {
        let folder = (path as NSString).deletingLastPathComponent
        HStack(spacing: 6) {
            Text(verbatim: (path as NSString).lastPathComponent).layoutPriority(1)
            Text(verbatim: folder).opacity(0.45).truncationMode(.head)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .help(path)
    }
}

private struct FolderTreeRow: View {
    let row: FolderRow
    let isOpen: Bool
    let isSelected: Bool
    let holdsSelected: Bool
    let chromeText: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .opacity(row.entry.isDirectory ? 0.5 : 0)
                    .frame(width: 10)
                name.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .opacity(isSelected ? 1 : row.entry.isHidden ? 0.5 : 0.78)
            .padding(.leading, 6 + CGFloat(row.level) * 14)
            .padding(.trailing, 8)
            .frame(height: 25)
            .background(FolderRowBackground(chromeText: chromeText, isSelected: isSelected, holdsSelected: holdsSelected && !isOpen))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.folder.map { "\($0) / \(row.entry.name)" } ?? row.entry.name)
        .accessibilityValue(row.entry.isDirectory ? (isOpen ? "Open" : "Closed") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("folder-tree-row")
    }

    private var name: Text {
        guard let folder = row.folder else { return Text(verbatim: row.entry.name) }
        return Text("\(Text(verbatim: folder + " / ").foregroundStyle(chromeText.opacity(0.55)))\(Text(verbatim: row.entry.name))")
    }
}
