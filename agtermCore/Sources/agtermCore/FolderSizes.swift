#if canImport(Darwin)
import Darwin
import Foundation

/// The space a folder takes on disk, folder by folder. It counts blocks, not lengths; a file with two names once; it follows
/// no link and stays on one disk.
public struct FolderSizes: Equatable, Sendable {
    public struct Item: Identifiable, Equatable, Sendable {
        public let path: String
        public let bytes: Int
        public let isDirectory: Bool
        /// How many files a line for the smaller files stands for.
        public var count = 1
        public var id: String { count > 1 ? path + "/" : path }
        public var name: String { (path as NSString).lastPathComponent }
    }

    struct Folder: Equatable, Sendable {
        var bytes = 0
        var folders: [String] = []
        /// The largest files directly inside, so memory follows the folders and not the files.
        var files: [Item] = []
        var others = 0
        var otherBytes = 0
    }

    static let filesKept = 50

    public let root: String
    public let countedAt: Date
    /// Whether some folder could not be read, so the total is a lower bound.
    public private(set) var isPartial = false
    var folders: [String: Folder] = [:]

    public var total: Int { folders[root]?.bytes ?? 0 }

    public func bytes(of path: String) -> Int? { folders[path]?.bytes }

    /// nil when the task was cancelled.
    public static func count(_ root: String, now: Date = Date()) -> FolderSizes? {
        var sizes = FolderSizes(root: root, countedAt: now)
        var open: [(path: String, folder: Folder)] = []
        var seen: Set<UInt64> = []
        let finished = walk(root) { kind, path, info in
            let bytes = Int(info.st_blocks) * 512
            switch kind {
            case .enters:
                open.append((path, Folder(bytes: bytes)))
            case .leaves:
                guard var (path, folder) = open.popLast() else { return true }
                folder.trim()
                sizes.folders[path] = folder
                if !open.isEmpty {
                    open[open.count - 1].folder.bytes += folder.bytes
                    open[open.count - 1].folder.folders.append(path)
                }
            case .refused:
                sizes.isPartial = true
            case .file:
                guard !open.isEmpty, info.st_nlink < 2 || seen.insert(info.st_ino).inserted else { return true }
                open[open.count - 1].folder.add(Item(path: path, bytes: bytes, isDirectory: false))
            }
            return true
        }
        return finished ? sizes : nil
    }

    /// What is directly inside a folder, largest first.
    public func items(in path: String) -> [Item] {
        guard let folder = folders[path] else { return [] }
        let inside = folder.folders.map { Item(path: $0, bytes: folders[$0]?.bytes ?? 0, isDirectory: true) } + folder.files
        let rest = folder.others > 0 ? [Item(path: path, bytes: folder.otherBytes, isDirectory: false, count: folder.others)] : []
        return inside.sorted { $0.bytes == $1.bytes ? $0.path < $1.path : $0.bytes > $1.bytes } + rest
    }

    /// The largest files anywhere under a folder: right for as many as each folder keeps. Git's own files are listed only for a
    /// folder inside `.git`.
    public func largest(under path: String) -> [Item] {
        var found: [Item] = [], open = [path]
        while let next = open.popLast(), let folder = folders[next] {
            found += folder.files
            open += folder.folders.filter { !$0.hasSuffix("/.git") }
        }
        return Array(found.sorted { $0.bytes == $1.bytes ? $0.path < $1.path : $0.bytes > $1.bytes }.prefix(Self.filesKept))
    }

    /// Takes out what was moved away, without counting again.
    public mutating func remove(_ path: String) {
        var parent = (path as NSString).deletingLastPathComponent
        let bytes: Int
        if let folder = folders[path] {
            bytes = folder.bytes
            folders = folders.filter { !FolderRows.holds(path, $0.key) }
            folders[parent]?.folders.removeAll { $0 == path }
        } else if let file = folders[parent]?.files.first(where: { $0.path == path }) {
            bytes = file.bytes
            folders[parent]?.files.removeAll { $0.path == path }
        } else {
            return
        }
        while FolderRows.holds(root, parent) {
            folders[parent]?.bytes -= bytes
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    enum Step { case enters, leaves, file, refused }

    /// Visits everything under `root` until `body` returns false; false when it stopped early.
    static func walk(_ root: String, _ body: (Step, String, stat) -> Bool) -> Bool {
        guard let start = strdup(root) else { return false }
        defer { free(start) }
        var paths: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return false }
        defer { fts_close(tree) }
        while let entry = fts_read(tree) {
            if Task.isCancelled { return false }
            let path = String(cString: entry.pointee.fts_path)
            let info = entry.pointee.fts_statp?.pointee ?? stat()
            let step: Step
            switch Int32(entry.pointee.fts_info) {
            case FTS_D: step = .enters
            case FTS_DP: step = .leaves
            case FTS_DNR:
                // it was entered already and is not left
                guard body(.refused, path, info), body(.leaves, path, info) else { return false }
                continue
            case FTS_ERR, FTS_NS: step = .refused
            default: step = .file
            }
            if !body(step, path, info) { fts_set(tree, entry, FTS_SKIP) }
        }
        return true
    }
}

extension FolderSizes.Folder {
    mutating func add(_ file: FolderSizes.Item) {
        bytes += file.bytes
        files.append(file)
        if files.count >= FolderSizes.filesKept * 4 { trim() }
    }

    mutating func trim() {
        guard files.count > FolderSizes.filesKept else { return }
        files.sort { $0.bytes > $1.bytes }
        others += files.count - FolderSizes.filesKept
        otherBytes += files[FolderSizes.filesKept...].reduce(0) { $0 + $1.bytes }
        files.removeLast(files.count - FolderSizes.filesKept)
    }
}

extension FolderFind {
    static let skipped: Set<String> = [".git", "node_modules"]
    static let filesLimit = 200_000

    /// Every file under the folder by its path below it, less what programs put there for themselves; nil when the task was cancelled.
    public static func files(in root: String) -> [String]? {
        var found: [String] = []
        let finished = FolderSizes.walk(root) { step, path, _ in
            switch step {
            case .enters: return path == root || (!skipped.contains((path as NSString).lastPathComponent) && found.count < filesLimit)
            case .file: if found.count < filesLimit, !path.hasSuffix("/.DS_Store") { found.append(String(path.dropFirst(root.count + 1))) }
            case .leaves, .refused: break
            }
            return true
        }
        return finished ? found : nil
    }
}
#endif
