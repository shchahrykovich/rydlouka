import Foundation

extension AppSettings {
    /// What stands for the workspace's name in `workspaceFolderTemplate`.
    public static let workspaceFolderToken = "{workspace}"

    /// The working directory a new session opens in, resolving `newSessionDirectory` against the supplied
    /// `currentSessionCwd` (the focused-pane cwd of `AppStore.newSessionDirectorySource`) and home.
    /// An unknown/nil mode, a blank `currentSessionCwd`, or a blank custom path all fall back to home.
    /// Host-free so `AppActions` and the tests share one resolution. A workspace with a folder of its own never gets here.
    public func resolveNewSessionCwd(currentSessionCwd: String?, home: String) -> String {
        switch NewSessionDirectory(rawValue: newSessionDirectory ?? "") ?? .home {
        case .home:
            return home
        case .currentSession:
            guard let cwd = currentSessionCwd, !cwd.isEmpty else { return home }
            return cwd
        case .custom:
            guard let dir = newSessionCustomDirectory, !dir.isEmpty else { return home }
            return dir
        }
    }

    /// The folder `workspaceFolderTemplate` gives the workspace `name`: the token stands for the name, and a template
    /// without it gets the name as its last component. nil without an absolute template or a usable name.
    /// The name is one path component, so it cannot lead out of the template's folder.
    public func workspaceDirectory(named name: String, home: String) -> String? {
        guard let stored = workspaceFolderTemplate?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let template = stored == "~" || stored.hasPrefix("~/") ? home + stored.dropFirst() : stored
        let component = String(name.trimmingCharacters(in: .whitespacesAndNewlines).map { character in
            character == "/" || character == ":" || character == "\0" || character.isNewline ? "-" : character
        })
        guard template.hasPrefix("/"), !component.isEmpty, component != ".", component != ".." else { return nil }
        guard template.contains(Self.workspaceFolderToken) else {
            return URL(fileURLWithPath: template, isDirectory: true).appendingPathComponent(component).path
        }
        return URL(fileURLWithPath: template.replacingOccurrences(of: Self.workspaceFolderToken, with: component)).standardizedFileURL.path
    }

    /// remoteNewSessionCwd is the directory a new session in a remote window asks its server for, nil for the
    /// server's default: the current row's directory and a custom directory are sent as they are, and home is the
    /// server account's own.
    public func remoteNewSessionCwd(currentSessionCwd: String?) -> String? {
        let cwd: String? = switch NewSessionDirectory(rawValue: newSessionDirectory ?? "") ?? .home {
        case .home: nil
        case .currentSession: currentSessionCwd
        case .custom: newSessionCustomDirectory
        }
        return cwd?.isEmpty == false ? cwd : nil
    }
}
