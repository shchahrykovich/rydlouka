import Foundation

/// How a chat's Claude Code session ended. A normal end closes the session; a failure stays on screen with its reason.
/// libghostty's own exit status cannot tell them apart: a Live session's child is the zmx client.
public enum ClaudeExitStatus {
    public static func folder(inState state: URL) -> URL { state.appendingPathComponent("chats/exits", isDirectory: true) }

    /// Whether the session's program ended with 0. The saved status is removed.
    public static func takeSucceeded(session: UUID, in folder: URL) -> Bool {
        let file = folder.appendingPathComponent(session.uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        return (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
    }
}
