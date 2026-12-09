import Foundation

/// The `icons/` folder of a state directory, holding every row icon image as `<uuid>.svg|png`. A file never changes
/// once written, so a remote viewer can cache it by name. Unreferenced files are kept: Recent Closed and a soft
/// close can still bring their rows back.
public struct IconStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// standard is `<stateDir>/icons`, `AGTERM_STATE_DIR` honored as by `WatermarkStorage`.
    public static func standard(stateDir: URL? = nil) -> IconStore {
        let base = stateDir
            ?? ProcessInfo.processInfo.environment["AGTERM_STATE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? PersistenceStore.defaultDirectory
        return IconStore(directory: base.appendingPathComponent("icons", isDirectory: true))
    }

    /// isValidName accepts only the names `put` writes, so no name can leave the folder.
    public static func isValidName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, ["svg", "png"].contains(parts[1]), let uuid = UUID(uuidString: String(parts[0])) else { return false }
        return uuid.uuidString.lowercased() == parts[0]
    }

    public func url(named name: String) -> URL? {
        IconStore.isValidName(name) ? directory.appendingPathComponent(name) : nil
    }

    public func contains(_ name: String) -> Bool {
        url(named: name).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    public func data(named name: String) -> Data? {
        url(named: name).flatMap { try? Data(contentsOf: $0) }
    }

    /// put checks the image and stores it, answering the name of an identical file already there instead of a copy.
    public func put(_ data: Data) -> Result<String, RowIconRejection> {
        RowIconFormat.detect(data).flatMap { format in
            if let existing = existingName(of: data, format: format) { return .success(existing) }
            let name = UUID().uuidString.lowercased() + "." + format.rawValue
            return write(data, named: name).map { name }
        }
    }

    /// store keeps an image fetched from another host under that host's name, refusing one whose content does not
    /// match the name's format.
    public func store(_ data: Data, named name: String) -> Result<Void, RowIconRejection> {
        guard IconStore.isValidName(name) else { return .failure(RowIconRejection("invalid icon name: \(name)")) }
        return RowIconFormat.detect(data).flatMap { format in
            guard name.hasSuffix("." + format.rawValue) else {
                return .failure(RowIconRejection("icon \(name) is not \(format.rawValue)"))
            }
            return write(data, named: name)
        }
    }

    private func write(_ data: Data, named name: String) -> Result<Void, RowIconRejection> {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
            return .success(())
        } catch {
            return .failure(RowIconRejection("could not save the icon: \(error.localizedDescription)"))
        }
    }

    private func existingName(of data: Data, format: RowIconFormat) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.first { name in
            guard name.hasSuffix("." + format.rawValue), IconStore.isValidName(name) else { return false }
            let url = directory.appendingPathComponent(name)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
            return size == data.count && (try? Data(contentsOf: url)) == data
        }
    }
}
