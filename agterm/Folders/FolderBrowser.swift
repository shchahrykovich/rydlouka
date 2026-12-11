import agtermCore
import Darwin
import Foundation
import Observation

/// What the view of one workspace folder shows: the open part of its tree and the chosen file. Both are read again
/// when they change on disk, while the view is on screen.
@MainActor
@Observable
final class FolderBrowser {
    struct Row: Identifiable, Equatable {
        let entry: FolderEntry
        let level: Int
        var id: String { entry.path }
    }

    let root: String
    private(set) var rows: [Row] = []
    private(set) var isRead = false
    private(set) var expanded: Set<String> = []
    private(set) var selected: String?
    /// Grows when the chosen file changes on disk.
    private(set) var revision = 0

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

    init(root: String) { self.root = root }

    func toggle(_ directory: String) {
        if expanded.remove(directory) == nil { expanded.insert(directory) }
        arrange()
        Task { await refresh() }
    }

    /// Chooses a file, or opens a folder, and opens the tree down to it. A pipe is read each time it is chosen.
    func show(_ path: String) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return }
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
        try move(URL(fileURLWithPath: path))
        let goes = { (other: String) in other == path || other.hasPrefix(path + "/") }
        let next = neighbor(of: path)
        listed = listed.filter { !goes($0.key) }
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
        let known = stamps, directories = [root] + expanded.sorted(), file = selected
        let changes = await Task.detached(priority: .userInitiated) {
            directories.compactMap { path -> (String, BoundedFile.FileStamp?, [FolderEntry])? in
                let stamp = Self.stamp(path)
                return stamp != nil && stamp == known[path] ? nil : (path, stamp, FolderListing.entries(of: path))
            }
        }.value
        for (path, stamp, entries) in changes {
            stamps[path] = stamp
            listed[path] = entries
        }
        if !changes.isEmpty || !isRead {
            isRead = true
            arrange()
        }
        if selected == nil, let first = FolderListing.firstFile(in: listed[root] ?? []) { return show(first) }
        guard let file, file == selected, case let stamp = Self.stamp(file), stamp != stamps[file] else { return }
        stamps[file] = stamp
        revision += 1
    }

    private func arrange() {
        func rows(of directory: String, level: Int) -> [Row] {
            (listed[directory] ?? []).flatMap { entry in
                [Row(entry: entry, level: level)]
                    + (entry.isDirectory && expanded.contains(entry.path) ? rows(of: entry.path, level: level + 1) : [])
            }
        }
        let next = rows(of: root, level: 0)
        if next != self.rows { self.rows = next }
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
