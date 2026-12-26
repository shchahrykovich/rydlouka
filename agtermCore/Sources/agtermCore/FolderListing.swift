import Foundation

/// A file or a folder in the tree of a workspace folder.
public struct FolderEntry: Equatable, Identifiable, Sendable {
    public let path: String
    public let isDirectory: Bool

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var isHidden: Bool { name.hasPrefix(".") }

    public init(path: String, isDirectory: Bool) {
        self.path = path
        self.isDirectory = isDirectory
    }
}

/// What the folder view makes on disk.
public enum FolderItem: Sendable {
    case file, folder
}

/// Reads the folders that the folder view shows.
public enum FolderListing {
    public enum NameFailure: LocalizedError {
        case empty, path

        public var errorDescription: String? {
            switch self {
            case .empty: "Type a name."
            case .path: "A name cannot have a slash in it, or be . or .."
            }
        }
    }

    /// Makes an empty file or folder `name` in `directory` and gives its path. It never replaces what is there.
    public static func make(_ item: FolderItem, named name: String, in directory: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw NameFailure.empty }
        guard name != ".", name != "..", !name.contains(where: { $0 == "/" || $0 == "\0" }) else { throw NameFailure.path }
        let path = (directory as NSString).appendingPathComponent(name)
        switch item {
        case .file: try Data().write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        case .folder: try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        }
        return path
    }

    /// How a file is shown: `text` is a guess until it is read.
    public enum Kind: Equatable, Sendable {
        case markdown, page, picture, drawing, pdf, text
    }

    private static let left: Set<String> = [".git", ".DS_Store"]
    private static let starts = ["readme.md", "index.md", "claude.md"]

    /// Folders first, then files, both by name as Finder sorts them.
    public static func entries(of directory: String) -> [FolderEntry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return names.filter { !left.contains($0) }.map { name in
            let path = (directory as NSString).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            return FolderEntry(path: path, isDirectory: isDirectory.boolValue)
        }.sorted { one, other in
            if one.isDirectory != other.isDirectory { return one.isDirectory }
            return one.name.compare(other.name, options: [.caseInsensitive, .numeric]) == .orderedAscending
        }
    }

    /// The file of a folder that holds one file and nothing else; nil for any other folder.
    public static func onlyFile(of directory: String) -> FolderEntry? {
        #if canImport(Darwin)
        // opening a folder that is only in the cloud would download it
        var info = stat()
        guard stat(directory, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        #endif
        guard let folder = opendir(directory) else { return nil }
        defer { closedir(folder) }
        var found: String?
        while let item = readdir(folder) {
            let name = withUnsafePointer(to: &item.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
            if name == "." || name == ".." || left.contains(name) { continue }
            if found != nil { return nil }
            found = name
        }
        guard let found, !found.hasPrefix(".") else { return nil }
        let path = (directory as NSString).appendingPathComponent(found)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return FolderEntry(path: path, isDirectory: false)
    }

    /// The file shown before the user chooses one: what the folder says about itself.
    public static func firstFile(in entries: [FolderEntry]) -> String? {
        starts.lazy.compactMap { name in entries.first { !$0.isDirectory && $0.name.lowercased() == name }?.path }.first
    }

    public static func kind(ofFile path: String) -> Kind {
        let type = (path as NSString).pathExtension.lowercased()
        if LinkPolicy.markdownExtensions.contains(type) { return .markdown }
        if LinkPolicy.imageExtensions.contains(type) { return .picture }
        if DocumentPage.extensions.contains(type) { return .page }
        if PdfPage.extensions.contains(type) { return .pdf }
        return type == "svg" ? .drawing : .text
    }

    private static let media: Set<String> = [
        "mp4", "m4v", "mov", "qt", "avi", "mkv", "webm", "mpg", "mpeg", "3gp", "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac", "ogg", "opus"
    ]

    /// Whether the name is of a video or a sound. `ts` is left out: in a project it is TypeScript.
    public static func isMedia(_ path: String) -> Bool {
        media.contains((path as NSString).pathExtension.lowercased())
    }

    /// The file or folder `name` inside `root`; nil when it is not there or lies outside.
    public static func path(of name: String, in root: String) -> String? {
        guard let path = MarkdownPage.lexicalPath(name, folder: root), FileManager.default.fileExists(atPath: path) else { return nil }
        return path
    }

    /// The folders between `root` and `path`, outermost first, which the tree opens to show `path`.
    public static func parents(of path: String, in root: String) -> [String] {
        var parents: [String] = []
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > root.count, folder.hasPrefix(root) {
            parents.insert(folder, at: 0)
            folder = (folder as NSString).deletingLastPathComponent
        }
        return parents
    }
}
