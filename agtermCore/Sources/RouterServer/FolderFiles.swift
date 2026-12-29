import Darwin
import Foundation
import UniformTypeIdentifiers

/// What a request path leads to in the folder of a folder route.
enum RouterFolderAnswer: Equatable {
    /// A file inside the folder, by its real path.
    case file(String)
    /// A folder without `index.html`: its entries, folders first.
    case listing([Entry])
    /// A folder asked for without the trailing `/`, which relative links in its pages need.
    case addSlash
    /// Missing, hidden, or outside the folder.
    case notFound
    case denied(String)
    /// The route's folder itself is missing or is not a folder.
    case folderGone(String)

    struct Entry: Equatable {
        let name: String
        let isFolder: Bool
    }
}

/// Finds files for folder routes. Names that start with `.` are never served, and a link that leads out of the folder
/// answers like a missing file.
enum FolderFiles {
    /// Reads the disk. `request` is the request path below the route path, still percent-encoded, without the query.
    static func answer(folder: String, request: String) -> RouterFolderAnswer {
        let root: String
        switch realPath(folder) {
        case .success(let path): root = path
        case .failure(let error): return error.isRefusal ? .denied(error.text) : .folderGone(error.text)
        }
        guard isFolder(root) else { return .folderGone("it is not a folder") }
        guard let decoded = decode(request) else { return .notFound }
        var path = root
        for segment in decoded.split(separator: "/") {
            guard !isHidden(segment) else { return .notFound }
            path += "/" + segment
        }
        switch inside(root, path) {
        case .failure(let error): return .denied(error.text)
        case .success(nil): return .notFound
        case .success(let real?):
            guard isFolder(real) else { return readable(real) }
            guard request.hasSuffix("/") else { return .addSlash }
            return openFolder(real, root: root)
        }
    }

    private static func openFolder(_ path: String, root: String) -> RouterFolderAnswer {
        switch inside(root, path + "/index.html") {
        case .failure(let error): return .denied(error.text)
        case .success(let index?) where !isFolder(index): return readable(index)
        case .success: break
        }
        guard let directory = opendir(path) else { return .denied(FileError(errno).text) }
        defer { closedir(directory) }
        var entries: [RouterFolderAnswer.Entry] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(validatingCString: $0) }
            }
            // only what a click can open: a link out of the folder is left out
            guard let name, !isHidden(name), case .success(let target?) = inside(root, path + "/" + name) else { continue }
            entries.append(.init(name: name, isFolder: isFolder(target)))
        }
        entries.sort { $0.isFolder == $1.isFolder ? $0.name.lowercased() < $1.name.lowercased() : $0.isFolder }
        return .listing(entries)
    }

    private static func readable(_ path: String) -> RouterFolderAnswer {
        guard access(path, R_OK) == 0 else { return .denied(FileError(errno).text) }
        return .file(path)
    }

    private static func isHidden(_ name: some StringProtocol) -> Bool {
        name.utf8.first == UInt8(ascii: ".") || name.utf8.contains { $0 == 0 || $0 == UInt8(ascii: "\\") }
    }

    /// The real path of `path` when it is inside `root` and no part of it below `root` is hidden; nil otherwise.
    private static func inside(_ root: String, _ path: String) -> Result<String?, FileError> {
        switch realPath(path) {
        case .failure(let error): return error.isRefusal ? .failure(error) : .success(nil)
        case .success(let real):
            if real == root { return .success(real) }
            guard real.hasPrefix(root + "/") else { return .success(nil) }
            return .success(real.dropFirst(root.count).split(separator: "/").contains(where: isHidden) ? nil : real)
        }
    }

    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func realPath(_ path: String) -> Result<String, FileError> {
        guard let resolved = realpath(path, nil) else { return .failure(FileError(errno)) }
        defer { free(resolved) }
        return .success(String(cString: resolved))
    }

    /// Nil for a broken escape or bytes that are not UTF-8.
    static func decode(_ text: String) -> String? {
        var bytes: [UInt8] = []
        var rest = Array(text.utf8)[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "%") else {
                bytes.append(byte)
                continue
            }
            guard let high = rest.popFirst().flatMap(hexValue), let low = rest.popFirst().flatMap(hexValue) else { return nil }
            bytes.append(high << 4 | low)
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        Character(UnicodeScalar(byte)).hexDigitValue.map(UInt8.init)
    }

    /// Text without a charset is read as Latin-1 by some browsers.
    static func contentType(_ path: String) -> String {
        let fileExtension = (path as NSString).pathExtension.lowercased()
        let type = webTypes[fileExtension] ?? UTType(filenameExtension: fileExtension)?.preferredMIMEType ?? "application/octet-stream"
        return type.hasPrefix("text/") ? "\(type); charset=utf-8" : type
    }

    /// Types a page depends on, where the system's answer is missing or not what browsers accept.
    private static let webTypes = [
        "html": "text/html", "htm": "text/html", "css": "text/css", "js": "text/javascript", "mjs": "text/javascript",
        "json": "application/json", "map": "application/json", "wasm": "application/wasm", "svg": "image/svg+xml",
        "webmanifest": "application/manifest+json", "md": "text/markdown", "txt": "text/plain", "csv": "text/csv",
        "ico": "image/x-icon", "webp": "image/webp", "avif": "image/avif", "woff": "font/woff", "woff2": "font/woff2",
    ]
}

private struct FileError: Error {
    let code: Int32

    init(_ code: Int32) {
        self.code = code
    }

    var text: String { String(cString: strerror(code)) }
    /// macOS privacy rules refuse with EPERM: the file is there.
    var isRefusal: Bool { code == EACCES || code == EPERM }
}
