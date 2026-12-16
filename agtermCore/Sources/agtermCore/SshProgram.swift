import Foundation

/// SshProgram is the ssh the app runs to reach other hosts. Every command names it `ssh` and finds it through PATH, so
/// the choice is one link in a directory the app puts first there; a link to a program that is gone is skipped.
public enum SshProgram {
    static let known = ["/opt/homebrew/bin/ssh", "/usr/local/bin/ssh", "/opt/local/bin/ssh"]

    /// installed lists the programs to offer beside the system ssh, the selected one included when it is gone.
    public static func installed(selected: String?) -> [String] {
        let found = known.filter(isInstalled)
        return found + [selected].compactMap(\.self).filter { !found.contains($0) }
    }

    public static func isInstalled(_ program: String) -> Bool { FileManager.default.isExecutableFile(atPath: program) }

    /// choose points the link at `program`, nil for the system ssh. Commands started after it use the new program.
    public static func choose(_ program: String?, in state: URL) throws {
        let link = directory(in: state).appendingPathComponent("ssh").path
        guard let program else {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil { try FileManager.default.removeItem(atPath: link) }
            return
        }
        try FileManager.default.createDirectory(at: directory(in: state), withIntermediateDirectories: true)
        let new = link + ".new"
        try? FileManager.default.removeItem(atPath: new)
        try FileManager.default.createSymbolicLink(atPath: new, withDestinationPath: program)
        // a rename, so a command starting now never finds the name missing
        guard rename(new, link) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// path is `current` with the link's directory first.
    public static func path(_ current: String?, in state: URL) -> String {
        let entries = (current ?? CommandPath.launchdDefault).split(separator: ":").map(String.init)
        let own = directory(in: state).path
        return ([own] + entries.filter { $0 != own }).joined(separator: ":")
    }

    private static func directory(in state: URL) -> URL { state.appendingPathComponent("ssh-program") }
}
