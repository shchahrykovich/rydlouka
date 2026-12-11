import Foundation

/// The text of a session's row in the sidebar's Open list (`SidebarLayout.open`).
@MainActor
public enum OpenSessionRow {
    /// The session's name without the sign a program puts before its window title (`✳ Fix the build`), since the row
    /// shows the status on its own. A name the user gave stays as it is.
    public static func name(of session: Session) -> String {
        let name = session.displayName
        return session.customName?.trimmedOrNil == nil ? withoutLeadingSign(name) : name
    }

    static func withoutLeadingSign(_ title: String) -> String {
        guard let first = title.first, let scalar = first.unicodeScalars.first else { return title }
        let rest = title.dropFirst()
        guard rest.first?.isWhitespace == true, isSign(scalar), let name = String(rest).trimmedOrNil else { return title }
        return name
    }

    // an emoji is a part of the title, a text symbol such as ✳, ◐ or a braille spinner frame is not
    private static func isSign(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .otherSymbol: !scalar.properties.isEmojiPresentation
        case .otherPunctuation: scalar == "·" || scalar == "•"
        default: false
        }
    }

    /// Where the session is: its workspace, then its folder when that adds a name, or the directory of a top-level session.
    public static func place(of session: Session, in workspace: Workspace) -> String {
        guard !workspace.isRoot else { return withTilde(session.focusedCwd) }
        guard let folder = workspace.folder(of: session), !folder.isNamed(workspace.name) else { return workspace.name }
        return "\(workspace.name) / \(folder.name)"
    }

    // Foundation on Linux has no abbreviatingWithTildeInPath
    private static func withTilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}

extension WorkspaceFolder {
    /// Whether the directory itself has this name; `name` can carry a number or differ from it.
    func isNamed(_ name: String) -> Bool {
        (path as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
    }
}

extension Workspace {
    /// The only folder of the workspace when both have the same name, so one row can stand for the two.
    public var folderOfTheSameName: WorkspaceFolder? {
        guard !isRoot, folders.count == 1, let folder = folders.first, folder.isNamed(name) else { return nil }
        return folder
    }
}
