import Foundation

/// Which open workspaces nothing has used for `delay`. The caller says what is quiet now and folds what is due.
public struct InactiveWorkspaceFold {
    public static let delay: TimeInterval = 5 * 60

    private var quietSince: [UUID: Date] = [:]

    public init() {}

    /// The workspaces of `quiet` that have been in it for the whole delay. One that leaves the set starts again.
    public mutating func due(quiet: Set<UUID>, now: Date) -> Set<UUID> {
        quietSince = quietSince.filter { quiet.contains($0.key) }
        for id in quiet where quietSince[id] == nil { quietSince[id] = now }
        return Set(quietSince.filter { now.timeIntervalSince($0.value) >= Self.delay }.keys)
    }

    /// Starts the delay again for a workspace that the user has just opened.
    public mutating func restart(_ id: UUID) { quietSince[id] = nil }
}
