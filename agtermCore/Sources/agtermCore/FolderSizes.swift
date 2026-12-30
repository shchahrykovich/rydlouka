#if !os(iOS)
#if canImport(Musl)
import Musl
#endif
import Foundation

/// The space a folder takes on disk, folder by folder. It counts blocks, not lengths; a file with two names once; it follows
/// no link and stays on one disk.
public struct FolderSizes: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let path: String
        public let bytes: Int
        public let isDirectory: Bool
        /// How many files a line for the smaller files stands for.
        public var count = 1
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
                guard var (path, folder) = open.popLast() else { return }
                folder.trim()
                sizes.folders[path] = folder
                if !open.isEmpty {
                    open[open.count - 1].folder.bytes += folder.bytes
                    open[open.count - 1].folder.folders.append(path)
                }
            case .refused:
                sizes.isPartial = true
            case .file:
                guard !open.isEmpty, info.st_nlink < 2 || seen.insert(UInt64(info.st_ino)).inserted else { return }
                open[open.count - 1].folder.add(Item(path: path, bytes: bytes, isDirectory: false))
            }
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

    enum Step { case enters, leaves, file, refused }

    /// Visits everything under `root` without following a link or leaving its disk; false when the task was cancelled.
    #if canImport(Darwin)
    static func walk(_ root: String, _ body: (Step, String, stat) -> Void) -> Bool {
        guard let start = strdup(root) else { return false }
        defer { free(start) }
        var paths: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return false }
        defer { fts_close(tree) }
        while let entry = fts_read(tree) {
            if Task.isCancelled { return false }
            let path = String(cString: entry.pointee.fts_path)
            let info = entry.pointee.fts_statp?.pointee ?? stat()
            switch Int32(entry.pointee.fts_info) {
            case FTS_D: body(.enters, path, info)
            case FTS_DP: body(.leaves, path, info)
            case FTS_DNR:
                // it was entered already and is not left
                body(.refused, path, info)
                body(.leaves, path, info)
            case FTS_ERR, FTS_NS: body(.refused, path, info)
            default: body(.file, path, info)
            }
        }
        return true
    }
    #else
    // musl has no fts
    static func walk(_ root: String, _ body: (Step, String, stat) -> Void) -> Bool {
        var open: [(path: String, info: stat, names: [String])] = []
        var top = stat()
        guard lstat(root, &top) == 0 else { return false }
        func enter(_ path: String, _ info: stat) {
            body(.enters, path, info)
            let names = info.st_dev == top.st_dev ? try? FileManager.default.contentsOfDirectory(atPath: path) : []
            if names == nil { body(.refused, path, info) }
            open.append((path, info, names ?? []))
        }
        enter(root, top)
        while let last = open.indices.last {
            if Task.isCancelled { return false }
            guard let name = open[last].names.popLast() else {
                let left = open.removeLast()
                body(.leaves, left.path, left.info)
                continue
            }
            let path = open[last].path + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0 else {
                body(.refused, path, info)
                continue
            }
            if info.st_mode & S_IFMT == S_IFDIR { enter(path, info) } else { body(.file, path, info) }
        }
        return true
    }
    #endif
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
#endif
