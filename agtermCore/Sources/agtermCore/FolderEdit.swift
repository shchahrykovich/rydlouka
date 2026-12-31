import Foundation

/// FolderEdit is one change a Files page makes to the files of its folder. Paths are relative to the root, and no edit
/// replaces a file that is there.
public enum FolderEdit: Codable, Equatable, Sendable {
    case newFile(String)
    case newFolder(String)
    /// rename gives the file or folder at a path another name in the same place.
    case rename(String, name: String)
    /// paste takes absolute paths. A copy whose name is taken gets a free one, a move is refused.
    case paste([String], into: String, moves: Bool)
    case trash(String)
}

#if !os(iOS)
extension FileTreeReader {
    /// edit answers with the path to show, nil when the file is gone. `takesAnyFile` is false for a page on another
    /// machine, which pastes only files of this folder.
    func edit(_ edit: FolderEdit, takesAnyFile: Bool) -> Result<String?, Failure> {
        do {
            switch edit {
            case .newFile(let path):
                try Data().write(to: URL(fileURLWithPath: free(path)), options: .withoutOverwriting)
                return .success(path)
            case .newFolder(let path):
                try FileManager.default.createDirectory(atPath: free(path), withIntermediateDirectories: false)
                return .success(path)
            case .rename(let path, let name): return .success(try rename(path, name))
            case .paste(let files, let folder, let moves): return .success(try paste(files, folder, moves, takesAnyFile))
            case .trash(let path):
                try Self.trash(existing(path))
                return .success(nil)
            }
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
    }

    /// isFolder is false for a link to one.
    static func isFolder(_ file: String) -> Bool { type(of: file) == .typeDirectory }

    private static func type(of file: String) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: file))?[.type] as? FileAttributeType
    }

    // the link itself is edited, never what it leads to, so only the folder it is in has to be inside the root
    private func place(_ path: String) throws -> String {
        let folder = FileTree.parent(of: path)
        guard Self.allowed(path), let parent = folder.isEmpty ? root : locate(folder) else { throw Failure(message: OverlayHtmlError.notInFolder(path)) }
        return parent + "/" + (path as NSString).lastPathComponent
    }

    private func existing(_ path: String) throws -> String {
        let file = try place(path)
        guard Self.type(of: file) != nil else { throw Failure(message: OverlayHtmlError.notInFolder(path)) }
        return file
    }

    private func free(_ path: String) throws -> String {
        let file = try place(path)
        guard Self.type(of: file) == nil else { throw Self.taken(file) }
        return file
    }

    private static func taken(_ file: String) -> Failure { Failure(message: "“\((file as NSString).lastPathComponent)” is already there") }

    private func rename(_ path: String, _ name: String) throws -> String {
        guard Self.allowed(name), !name.contains("/") else { throw Failure(message: "“\(name)” cannot be a file name") }
        let old = try existing(path), folder = FileTree.parent(of: path), new = folder.isEmpty ? name : folder + "/" + name
        guard new != path else { return path }
        let file = try place(new)
        // on a disk that ignores case the new name finds the file itself
        if name.lowercased() == (path as NSString).lastPathComponent.lowercased(), Self.isSame(old, file) {
            guard Foundation.rename(old, file) == 0 else { throw Failure(message: String(cString: strerror(errno))) }
            return new
        }
        guard Self.type(of: file) == nil else { throw Self.taken(file) }
        try FileManager.default.moveItem(atPath: old, toPath: file)
        return new
    }

    private static func isSame(_ one: String, _ other: String) -> Bool {
        func number(_ file: String) -> UInt64? { ((try? FileManager.default.attributesOfItem(atPath: file))?[.systemFileNumber] as? NSNumber)?.uint64Value }
        return number(one) != nil && number(one) == number(other)
    }

    private func paste(_ files: [String], _ folder: String, _ moves: Bool, _ takesAnyFile: Bool) throws -> String? {
        guard let into = folder.isEmpty ? root : locate(folder), Self.isFolder(Self.resolved(into)) else { throw Failure(message: OverlayHtmlError.notInFolder(folder)) }
        let real = Self.resolved(into)
        // all are checked first, so a refusal leaves nothing half done
        let wanted = try files.map { file -> (from: String, name: String, isThere: Bool) in
            let from = LinkPolicy.lexicallyNormalizedAbsolutePath(file), name = (from as NSString).lastPathComponent
            if !takesAnyFile { _ = try FileTree.relative(from, to: root).map(existing) ?? { throw Failure(message: OverlayHtmlError.notInFolder(file)) }() }
            guard Self.type(of: from) != nil else { throw Failure(message: "“\(name)” is not there any more") }
            guard Self.allowed(name) else { throw Failure(message: "“\(name)” cannot be pasted here") }
            let parent = Self.resolved((from as NSString).deletingLastPathComponent), isThere = parent == real
            if Self.isFolder(from), (real + "/").hasPrefix((parent == "/" ? "" : parent) + "/" + name + "/") { throw Failure(message: "“\(name)” cannot go into itself") }
            if moves, !isThere, Self.type(of: into + "/" + name) != nil { throw Self.taken(name) }
            return (from, name, isThere)
        }
        var last: String?
        for file in wanted {
            var name = file.name
            if moves {
                if !file.isThere { try FileManager.default.moveItem(atPath: file.from, toPath: into + "/" + name) }
            } else {
                name = Self.freeName(name, isFolder: Self.isFolder(file.from), in: into)
                try FileManager.default.copyItem(atPath: file.from, toPath: into + "/" + name)
            }
            last = folder.isEmpty ? name : folder + "/" + name
        }
        return last
    }

    private static func freeName(_ name: String, isFolder: Bool, in folder: String) -> String {
        let type = isFolder ? "" : (name as NSString).pathExtension, end = type.isEmpty ? "" : "." + type
        let names = sequence(first: 0) { $0 + 1 }.lazy.map { $0 == 0 ? name : name.dropLast(end.count) + ($0 == 1 ? " copy" : " copy \($0)") + end }
        return names.first { self.type(of: folder + "/" + $0) == nil } ?? name
    }

    private static func trash(_ file: String) throws {
        #if os(macOS)
        try FileManager.default.trashItem(at: URL(fileURLWithPath: file), resultingItemURL: nil)
        #else
        let data = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory() + "/.local/share"
        try trash(file, to: data + "/Trash")
        #endif
    }

    /// trash follows the freedesktop.org layout, which file managers on Linux restore from.
    static func trash(_ file: String, to trash: String) throws {
        let fm = FileManager.default, files = trash + "/files", info = trash + "/info"
        for folder in [files, info] { try fm.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        let name = freeName((file as NSString).lastPathComponent, isFolder: isFolder(file), in: files), note = info + "/" + name + ".trashinfo"
        let date = DateFormatter()
        (date.locale, date.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd'T'HH:mm:ss")
        let path = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file
        try Data("[Trash Info]\nPath=\(path)\nDeletionDate=\(date.string(from: Date()))\n".utf8).write(to: URL(fileURLWithPath: note))
        do { try fm.moveItem(atPath: file, toPath: files + "/" + name) } catch {
            try? fm.removeItem(atPath: note)
            throw error
        }
    }
}
#endif
