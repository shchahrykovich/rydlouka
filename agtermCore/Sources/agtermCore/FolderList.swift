import Foundation

/// FolderList is what the Files page of a workspace folder shows: its files, what changed in them, their sizes, or the commits.
public enum FolderList: String, CaseIterable, Codable, Sendable {
    case files, changes, sizes, history
}
