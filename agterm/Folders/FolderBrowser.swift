import agtermCore
import AppKit
import Darwin
import Foundation
import Observation

/// What the view of one workspace folder shows: its files, its changes or its sizes, and the chosen file. The tree and
/// the file are read again when they change on disk, while the view is on screen.
@MainActor
@Observable
final class FolderBrowser {
    /// A changed file and what it is compared with.
    struct ShownChange: Equatable {
        let change: FolderChange
        let tree: String
        /// The worktree it is in; nil for a change that is not committed here.
        var work: WorktreeWork?
    }

    let root: String
    private(set) var rows: [FolderRow] = []
    private(set) var isRead = false
    private(set) var expanded: Set<String> = []
    private(set) var selected: String?
    /// The folder made last, which the tree scrolls to.
    private(set) var made: String?
    /// Grows when the chosen file changes on disk.
    private(set) var revision = 0
    /// Hidden items in the open part of the tree.
    private(set) var hiddenCount = 0
    var showsHidden = false { didSet { arrange() } }
    var query = "" { didSet { if query != oldValue { find() } } }
    var isSearching: Bool { query.contains { !$0.isWhitespace } }
    /// The files that fit `query`; nil until they are looked up.
    private(set) var found: [String]?
    /// Grows when ⌘F asks for the search field.
    var searchRequests = 0

    var changes: FolderChanges?
    var hasReadChanges = false
    /// Counts the reads of the changes, so the shown one is compared again.
    var changeReads = 0
    var shownChange: ShownChange?
    /// The groups and worktrees opened in the list of changes.
    var openGroups: Set<String> = []
    var worktreeBytes: [String: Int] = [:]

    var sizes: FolderSizes?
    var isCounting = false
    var ignored: Set<String> = []
    var openSizes: Set<String> = []
    /// The folder whose largest files are listed.
    var sizedFolder: String

    private(set) var editor: FolderEditor?
    private(set) var isEditable = false
    /// How far down the shown page is, from 0 to 1.
    @ObservationIgnored var readPlace: (() async -> Double)?

    @ObservationIgnored private var lone: [String: FolderEntry] = [:]
    @ObservationIgnored private var closedStamps: [String: BoundedFile.FileStamp] = [:]
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var files: [String]?
    @ObservationIgnored private var listed: [String: [FolderEntry]] = [:]
    @ObservationIgnored private var stamps: [String: BoundedFile.FileStamp] = [:]

    // a window keeps the place in a folder while another view is shown
    private static var open: [UUID: FolderBrowser] = [:]

    static func of(_ folder: WorkspaceFolder) -> FolderBrowser {
        if let browser = open[folder.id] { return browser }
        let browser = FolderBrowser(root: folder.path)
        open[folder.id] = browser
        return browser
    }

    init(root: String) {
        self.root = root
        sizedFolder = root
    }

    func toggle(_ directory: String) {
        if expanded.remove(directory) == nil { expanded.insert(directory) }
        arrange()
        Task { await refresh() }
    }

    /// Chooses a file, or opens a folder, and opens the tree down to it. A pipe is read each time it is chosen.
    func show(_ path: String) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return }
        if !isDirectory.boolValue, path != selected, !leaveEditor() { return NSSound.beep() }
        expanded.formUnion(FolderListing.parents(of: path, in: root))
        if isDirectory.boolValue {
            if path != root { expanded.insert(path) }
        } else if selected != path {
            selected = path
            stamps[path] = Self.stamp(path)
        } else if PipeFile.isPipe(path) {
            revision += 1
        }
        arrange()
        Task { await refresh() }
    }

    /// Moves a file or a folder to the Trash. When it held the shown file, the next file of the same folder is shown.
    func trash(_ path: String, with move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let goes = { (other: String) in FolderRows.holds(path, other) }
        if let editor, goes(editor.path), !leaveEditor() { return NSSound.beep() }
        try move(URL(fileURLWithPath: path))
        sizes?.remove(path)
        files = nil
        let next = neighbor(of: path)
        listed = listed.filter { !goes($0.key) }
        lone = lone.filter { !goes($0.value.path) }
        expanded = expanded.filter { !goes($0) }
        let directory = (path as NSString).deletingLastPathComponent
        listed[directory]?.removeAll { $0.path == path }
        if let selected, goes(selected) {
            self.selected = next
            if let next { stamps[next] = Self.stamp(next) }
        }
        arrange()
        Task { await refresh() }
    }

    /// Makes an empty file or folder in `directory` and opens the tree down to it. A new file is shown.
    func make(_ item: FolderItem, named name: String, in directory: String) throws {
        if item == .file, !leaveEditor() { return NSSound.beep() }
        let path = try FolderListing.make(item, named: name, in: directory)
        query = ""
        let entries = FolderListing.entries(of: directory)
        listed[directory] = entries
        lone[directory] = entries.count == 1 && !entries[0].isDirectory && !entries[0].isHidden ? entries[0] : nil
        if item == .file { return show(path) }
        expanded.formUnion(FolderListing.parents(of: path, in: root))
        made = path
        if (path as NSString).lastPathComponent.hasPrefix(".") { showsHidden = true }
        arrange()
        Task { await refresh() }
    }

    private func neighbor(of path: String) -> String? {
        let files = (listed[(path as NSString).deletingLastPathComponent] ?? []).filter { !$0.isDirectory || $0.path == path }
        guard let index = files.firstIndex(where: { $0.path == path }) else { return nil }
        return (files.dropFirst(index + 1).first ?? files.prefix(index).last).map(\.path)
    }

    /// Reads what changed, once a second, until the view goes away.
    func watch() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func refresh() async {
        let known = stamps, knownClosed = closedStamps, directories = [root] + expanded.sorted(), file = selected, listed = self.listed
        let (changes, inside) = await Task.detached(priority: .userInitiated) {
            let changes = directories.compactMap { path -> (String, BoundedFile.FileStamp?, [FolderEntry])? in
                let stamp = Self.stamp(path)
                return stamp != nil && stamp == known[path] ? nil : (path, stamp, FolderListing.entries(of: path))
            }
            // a folder on screen that is closed is read only to know whether it holds a single file
            let shown = listed.merging(changes.map { ($0.0, $0.2) }) { $1 }
            let closed = directories.flatMap { shown[$0] ?? [] }.filter { $0.isDirectory && shown[$0.path] == nil }
            let inside = closed.compactMap { entry -> (String, BoundedFile.FileStamp?, FolderEntry?)? in
                let stamp = Self.stamp(entry.path)
                return stamp == knownClosed[entry.path] ? nil : (entry.path, stamp, FolderListing.onlyFile(of: entry.path))
            }
            return (changes, inside)
        }.value
        for (path, stamp, file) in inside where self.listed[path] == nil {
            closedStamps[path] = stamp
            lone[path] = file
        }
        for (path, stamp, entries) in changes {
            stamps[path] = stamp
            self.listed[path] = entries
            lone[path] = entries.count == 1 && !entries[0].isDirectory && !entries[0].isHidden ? entries[0] : nil
        }
        if !changes.isEmpty || !inside.isEmpty || !isRead {
            isRead = true
            arrange()
        }
        if selected == nil, let first = FolderListing.firstFile(in: self.listed[root] ?? []) { return show(first) }
        guard let file, file == selected, case let stamp = Self.stamp(file), stamp != stamps[file] else { return }
        stamps[file] = stamp
        revision += 1
        editor?.check()
    }

    // MARK: - Editing

    /// Learns whether the shown file can be edited here.
    func checkEditable() async {
        guard let file = selected else { return isEditable = false }
        let editable = await Task.detached(priority: .userInitiated) {
            ![.picture, .pdf].contains(FolderListing.kind(ofFile: file)) && !PipeFile.isPipe(file) && Darwin.access(file, W_OK) == 0 && FileSave.read(file) != nil
        }.value
        if file == selected { isEditable = editable }
    }

    func edit() async {
        guard editor == nil, let file = selected else { return }
        let place = await readPlace?() ?? 0
        guard file == selected, editor == nil else { return }
        editor = FolderEditor(path: file, place: place)
        if editor == nil { NSSound.beep() }
    }

    /// Saves and ends the edit; false when it could not be saved, and then it stays.
    @discardableResult
    func leaveEditor() -> Bool {
        guard let editor else { return true }
        guard editor.save() else { return false }
        dropEditor()
        return true
    }

    func dropEditor() {
        guard editor != nil else { return }
        editor = nil
        if let selected { stamps[selected] = Self.stamp(selected) }
        revision += 1
    }

    /// Saves every open edit; the names of the files that could not be saved.
    static func saveAll() -> [String] {
        open.values.filter { !$0.leaveEditor() }.compactMap { $0.editor.map { ($0.path as NSString).lastPathComponent } }
    }

    // MARK: - Search

    private func find() {
        search?.cancel()
        guard isSearching else { return (found, files, search) = (nil, nil, nil) }
        let query = query
        search = Task { [root] in
            if files == nil {
                let read = Task.detached(priority: .userInitiated) { FolderFind.files(in: root) }
                let all = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
                guard !Task.isCancelled else { return }
                files = all
            }
            let all = files ?? []
            let matches = await Task.detached(priority: .userInitiated) { FolderFind.matches(query, in: all) }.value
            if !Task.isCancelled { found = matches }
        }
    }

    private func arrange() {
        let next = FolderRows.arrange(root: root, contents: .init(listed: listed, lone: lone), expanded: expanded, showsHidden: showsHidden, shown: selected)
        if next != rows { rows = next }
        let hidden = ([root] + expanded).reduce(0) { $0 + (listed[$1] ?? []).count(where: \.isHidden) }
        if hidden != hiddenCount { hiddenCount = hidden }
    }

    nonisolated private static func stamp(_ path: String) -> BoundedFile.FileStamp? {
        var info = Darwin.stat()
        guard stat(path, &info) == 0 else { return nil }
        // reading a pipe changes it, and can make its program ask the user again
        if info.st_mode & S_IFMT == S_IFIFO { return BoundedFile.FileStamp(device: 0, inode: 0, size: 0, modifiedSeconds: 0, modifiedNanoseconds: 0) }
        return BoundedFile.FileStamp(device: UInt64(truncatingIfNeeded: info.st_dev), inode: info.st_ino, size: Int(info.st_size),
                                     modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec)
    }
}
