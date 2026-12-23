import Foundation

/// What the list of the folder view shows.
public enum FolderList: String, CaseIterable, Codable, Sendable {
    case files, changes, sizes

    public var title: String { rawValue.capitalized }
}

/// A line of the file tree.
public struct FolderRow: Identifiable, Equatable, Sendable {
    public let entry: FolderEntry
    public let level: Int
    /// The folder in front of its only file, which share a line.
    public let folder: String?
    public var id: String { entry.path }
}

public enum FolderRows {
    /// What the folders hold: `lone` has the only file of each folder that holds nothing else.
    public struct Contents {
        let listed: [String: [FolderEntry]]
        let lone: [String: FolderEntry]

        public init(listed: [String: [FolderEntry]], lone: [String: FolderEntry]) {
            self.listed = listed
            self.lone = lone
        }
    }

    /// A hidden item on the way to `shown` is listed anyway.
    public static func arrange(root: String, contents: Contents, expanded: Set<String>, showsHidden: Bool, shown: String?) -> [FolderRow] {
        func rows(of directory: String, level: Int) -> [FolderRow] {
            (contents.listed[directory] ?? []).flatMap { entry -> [FolderRow] in
                guard showsHidden || !entry.isHidden || holds(entry.path, shown) else { return [] }
                if let file = contents.lone[entry.path] { return [FolderRow(entry: file, level: level, folder: entry.name)] }
                let inside = entry.isDirectory && expanded.contains(entry.path) ? rows(of: entry.path, level: level + 1) : []
                return [FolderRow(entry: entry, level: level, folder: nil)] + inside
            }
        }
        return rows(of: root, level: 0)
    }

    /// Whether `path` is `other` or a folder above it.
    public static func holds(_ path: String, _ other: String?) -> Bool {
        guard let other else { return false }
        return other == path || other.hasPrefix(path + "/")
    }
}

public enum FolderFind {
    public static let limit = 200

    /// Paths below the folder that fit `query`: names that start with it, then other names, then paths.
    public static func matches(_ query: String, in paths: [String]) -> [String] {
        let words = query.lowercased().split(separator: " ")
        guard let first = words.first else { return [] }
        var groups: [[String]] = [[], [], []]
        for path in paths {
            let lowered = path.lowercased()
            guard words.allSatisfy({ lowered.contains($0) }) else { continue }
            let name = lowered[(lowered.lastIndex(of: "/").map { lowered.index(after: $0) } ?? lowered.startIndex)...]
            let group = name.hasPrefix(first) ? 0 : words.allSatisfy { name.contains($0) } ? 1 : 2
            groups[group].append(path)
            if groups[0].count == limit { break }
        }
        return Array(groups.joined().prefix(limit))
    }
}
