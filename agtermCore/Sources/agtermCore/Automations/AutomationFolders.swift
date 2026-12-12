import Foundation

/// The folders of the Automations list. A folder is the name in `AutomationJob.folder`, so it exists while a job is in it.
public struct AutomationFolderGroup: Equatable, Identifiable, Sendable {
    /// nil for the jobs in no folder, which come last.
    public var name: String?
    public var jobs: [AutomationNode]

    public var id: String { name ?? "" }
}

public enum AutomationFolders {
    /// The folders by name, then the jobs in none; the jobs keep their order.
    public static func groups(_ jobs: [AutomationNode]) -> [AutomationFolderGroup] {
        let named = Dictionary(grouping: jobs.filter { $0.job.folder != nil }) { $0.job.folder ?? "" }
        let loose = jobs.filter { $0.job.folder == nil }
        return names(jobs).map { AutomationFolderGroup(name: $0, jobs: named[$0] ?? []) } + (loose.isEmpty ? [] : [AutomationFolderGroup(name: nil, jobs: loose)])
    }

    public static func names(_ jobs: [AutomationNode]) -> [String] {
        Set(jobs.compactMap(\.job.folder)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
