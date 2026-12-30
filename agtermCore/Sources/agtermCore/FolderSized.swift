import Foundation

/// FolderSized is what a Files page shows of a `FolderSizes`: the opened folders and the largest files of the chosen one. All
/// paths are relative to the root, which is the empty path.
public struct FolderSized: Codable, Equatable, Sendable {
    public struct Scope: Codable, Sendable {
        let open: Set<String>
        let folder: String
        let again: Bool

        public init(open: Set<String>, folder: String, again: Bool) {
            self.open = open
            self.folder = folder
            self.again = again
        }
    }

    public struct Item: Codable, Identifiable, Equatable, Sendable {
        /// path is the folder's own for a line that stands for its smaller files.
        public let path: String
        public let bytes: Int
        public let isDirectory: Bool
        /// count is how many files a line for the smaller files stands for.
        public let count: Int
        public let isIgnored: Bool
        public var id: String { count > 1 ? path + "/" : path }
        public var name: String { (path as NSString).lastPathComponent }
    }

    public struct Line: Identifiable, Equatable, Sendable {
        public let item: Item
        public let depth: Int
        public let isOpen: Bool
        /// isIgnored is true below an ignored folder too.
        public let isIgnored: Bool
        public var id: String { item.id }
    }

    let folders: [String: [Item]]
    /// folder is the one `largest` is of: the root once the asked one is gone.
    public let folder: String
    public let largest: [Item]
    public let total: Int
    public let countedAt: Date
    /// isPartial is true when some folder could not be read, so the total is a lower bound.
    public let isPartial: Bool

    /// lines is the tree with the folders in `open` opened, largest first.
    public func lines(open: Set<String>) -> [Line] {
        func inside(_ folder: String, _ depth: Int, _ ignored: Bool) -> [Line] {
            (folders[folder] ?? []).flatMap { item -> [Line] in
                let ignored = ignored || item.isIgnored, isOpen = item.isDirectory && open.contains(item.path)
                return [Line(item: item, depth: depth, isOpen: isOpen, isIgnored: ignored)] + (isOpen ? inside(item.path, depth + 1, ignored) : [])
            }
        }
        return inside("", 0, false)
    }
}

#if !os(iOS)
extension FolderSized {
    /// init takes `ignored` as absolute paths.
    init(_ sizes: FolderSizes, ignored: Set<String>, _ scope: Scope) {
        let root = sizes.root
        func full(_ path: String) -> String { path.isEmpty ? root : root + "/" + path }
        func item(_ item: FolderSizes.Item) -> Item {
            Item(path: String(item.path.dropFirst(root.count + 1)), bytes: item.bytes, isDirectory: item.isDirectory, count: item.count,
                 isIgnored: item.count == 1 && ignored.contains(item.path))
        }
        folder = sizes.bytes(of: full(scope.folder)) == nil ? "" : scope.folder
        folders = Dictionary(uniqueKeysWithValues: scope.open.union([""]).map { ($0, sizes.items(in: full($0)).map(item)) })
        largest = sizes.largest(under: full(folder)).map(item)
        (total, countedAt, isPartial) = (sizes.total, sizes.countedAt, sizes.isPartial)
    }
}
#endif
