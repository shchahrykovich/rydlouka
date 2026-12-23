import Foundation

/// Writes a text file that other programs read at the same time.
public enum FileSave {
    public enum Failure: Error, Equatable, Sendable {
        /// The file holds something other than what the caller read.
        case changed
        case failed(String)
    }

    /// The file as text that a save gives back byte for byte; nil when it cannot be edited here.
    public static func read(_ path: String) -> String? {
        guard case .success(let data) = BoundedFile.read(path: path, maxBytes: TextPage.maxBytes), let text = TextPage.validate(data),
              Data(text.utf8) == data else { return nil }
        return text
    }

    /// Replaces the file in one step, so no reader sees half of it. `expected` is what the caller read, nil for a file that was not there.
    public static func write(_ text: String, to path: String, expecting expected: String?) throws {
        // renaming over a link would replace the link
        let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var info = stat()
        let exists = stat(path, &info) == 0
        guard exists == (expected != nil) else { throw Failure.changed }
        guard !exists || info.st_mode & S_IFMT == S_IFREG else { throw Failure.failed("This is not a regular file.") }
        // by bytes: strings that only differ in how an accent is written are equal
        if let expected, read(path).map({ $0.utf8.elementsEqual(expected.utf8) }) != true { throw Failure.changed }
        guard !exists || access(path, W_OK) == 0 else { throw Failure.failed("You have no permission to change this file.") }
        // a new file under the name would leave the other names of this one with the old text
        if exists, info.st_nlink > 1 { return try put(text, in: open(path, O_WRONLY | O_TRUNC | O_CLOEXEC)) }

        let beside = (path as NSString).deletingLastPathComponent + "/.\(UUID().uuidString).saving"
        do {
            try put(text, in: open(beside, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, exists ? 0o600 : 0o644))
            if exists {
                #if canImport(Darwin)
                copyfile(path, beside, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
                #endif
                _ = chown(beside, info.st_uid, info.st_gid)
                guard chmod(beside, info.st_mode & 0o7777) == 0 else { throw Self.last }
            }
            guard rename(beside, path) == 0 else { throw Self.last }
        } catch {
            unlink(beside)
            throw error
        }
    }

    private static var last: Failure { .failed(String(cString: strerror(errno)) + ".") }

    private static func put(_ text: String, in file: Int32) throws {
        guard file >= 0 else { throw last }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data(text.utf8))
            try handle.synchronize()
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
    }
}
