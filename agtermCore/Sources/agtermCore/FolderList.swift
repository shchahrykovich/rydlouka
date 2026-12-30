import Foundation

/// FolderList is what the Files page of a workspace folder shows: its files, what changed in them, or their sizes.
public enum FolderList: String, CaseIterable, Codable, Sendable {
    case files, changes, sizes
}
