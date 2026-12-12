import AppKit
import ClaudeUsage
import Foundation

/// The Claude configurations, their sessions and their limits, read in the background while a window is visible.
/// One instance serves every window and Settings. `claude.json` is read again on each pass, so an
/// edit of the file shows here too.
@MainActor @Observable
final class ClaudeUsageModel {
    private(set) var configurations = ClaudeConfigurations()
    private(set) var snapshots: [String: UsageArchive.Snapshot] = [:]
    private(set) var weeks: [String: WeekStatus] = [:]
    /// Codex's sessions and limits, when it has a sessions folder on this Mac.
    private(set) var codex: CodexUsage?
    /// By Claude session id.
    private(set) var running: [String: RunningSession] = [:]
    /// The login of each configuration; no entry means nobody is logged in.
    private(set) var accounts: [String: String] = [:]
    /// Why the last reading of the limits failed, by configuration.
    private(set) var limitFailures: [String: String] = [:]
    /// The configurations whose folder exists, so a Mac without Claude Code shows nothing about it.
    private(set) var present: Set<String> = []
    private(set) var isReadingLimits = false
    /// False until the first pass ends.
    private(set) var isLoaded = false
    /// Set by an item that opens Settings on the Claude tab; Settings takes it.
    var opensSettingsTab = false
    /// Why `claude.json` cannot be used.
    private(set) var problem: String?

    @ObservationIgnored private let archive: UsageArchive
    @ObservationIgnored private var codexFiles = CodexUsage()
    @ObservationIgnored private let isEnabled: Bool
    @ObservationIgnored private let readsCodex: Bool
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var refreshedAt = Date.distantPast
    @ObservationIgnored private var limitsTriedAt = Date.distantPast
    /// Counts the saved changes, so a pass that began before one does not bring the old list back.
    @ObservationIgnored private var edits = 0

    private static let refreshEvery: TimeInterval = 60
    /// How soon a window that comes to the front gets new numbers.
    private static let checkEvery: Duration = .seconds(3)
    private static let limitsEvery: TimeInterval = 600

    init(state: URL, isEnabled: Bool = true, readsCodex: Bool = true) {
        archive = UsageArchive(state: state)
        self.isEnabled = isEnabled
        self.readsCodex = readsCodex
        do { configurations = try ClaudeConfigurations.load(from: state) } catch { problem = error.localizedDescription }
    }

    /// A UI test must not read the real `~/.claude`, so it gets usage only with a `claude.json` of its own, and never
    /// the real `~/.codex`.
    static func live(state: URL) -> ClaudeUsageModel {
        let hasOwnList = FileManager.default.fileExists(atPath: state.appendingPathComponent("claude.json").path)
        return ClaudeUsageModel(state: state, isEnabled: !agtermApp.isHostedUnitTest && (!ContentView.isUITestLaunch || hasOwnList),
                                 readsCodex: !ContentView.isUITestLaunch)
    }

    /// Idempotent: every window's scene task calls it.
    func start() {
        guard isEnabled, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let isVisible = NSApp.occlusionState.contains(.visible)
                // the first pass does not wait for a visible window, so the numbers are there when it comes to the front
                if !isLoaded || (isVisible && Date().timeIntervalSince(refreshedAt) >= Self.refreshEvery) { await refresh() }
                if isVisible, limitsAreOld { await reloadLimits() }
                try? await Task.sleep(for: Self.checkEvery)
            }
        }
    }

    // MARK: - Reading

    /// The configurations shown in the status bar.
    var inStatusBar: [ClaudeConfiguration] { configurations.all.filter { $0.showsLimits && present.contains($0.id) } }

    /// The configurations whose sessions Usage counts.
    var counted: [ClaudeConfiguration] { configurations.all.filter(\.countsSessions) }

    /// nil stands for every counted Claude configuration.
    func sessions(of configuration: String?) -> [UsageSession] {
        if configuration == CodexUsage.configurationID { return codex?.sessions ?? [] }
        let chosen = counted.filter { configuration == nil || $0.id == configuration }.compactMap { snapshots[$0.id]?.sessions }
        return chosen.count == 1 ? chosen[0] : chosen.joined().sorted { $0.updatedAt > $1.updatedAt }
    }

    func session(_ id: String) -> UsageSession? {
        for snapshot in snapshots.values {
            if let found = snapshot.sessions.first(where: { $0.id == id }) { return found }
        }
        return nil
    }

    /// Reads what is new in the transcripts of every configuration.
    func refresh() async {
        let (archive, edit, codexFiles) = (archive, edits, readsCodex ? codexFiles : nil)
        refreshedAt = Date()
        let pass = await Background.run(.utility) { Pass.read(archive, codex: codexFiles) }
        if let found = pass.codex {
            self.codexFiles = found
            codex = found.isPresent ? found : nil
        }
        guard edit == edits else { return }
        switch pass.list {
        case let .success(list):
            problem = nil
            if list != configurations { configurations = list }
        case let .failure(error):
            problem = error.localizedDescription
        }
        snapshots = pass.snapshots
        weeks = pass.snapshots.compactMapValues { $0.week() }
        running = pass.running
        accounts = pass.accounts
        present = pass.present
        isLoaded = true
    }

    private var limitsAreOld: Bool {
        let now = Date()
        guard now.timeIntervalSince(limitsTriedAt) > Self.limitsEvery else { return false }
        return inStatusBar.contains { now.timeIntervalSince(snapshots[$0.id]?.plan?.limits.readAt ?? .distantPast) > Self.limitsEvery }
    }

    /// Asks Claude Code for the limits of every configuration that is logged in or was never read. It takes seconds.
    func reloadLimits() async {
        guard !isReadingLimits else { return }
        isReadingLimits = true
        limitsTriedAt = Date()
        defer { isReadingLimits = false }
        let archive = archive
        await withTaskGroup(of: (ClaudeConfiguration, Result<UsageArchive.Snapshot, Error>).self) { group in
            for configuration in configurations.all where present.contains(configuration.id) {
                group.addTask {
                    (configuration, await Background.run(.utility) { Result { try archive.readLimits(configuration) } })
                }
            }
            for await (configuration, result) in group where configurations[configuration.id] != nil {
                switch result {
                case let .success(snapshot):
                    snapshots[configuration.id] = snapshot
                    weeks[configuration.id] = snapshot.week()
                    limitFailures[configuration.id] = nil
                case let .failure(error):
                    limitFailures[configuration.id] = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Changing the configurations

    /// Applies `change` to the saved list, so an edit of the file a moment ago is kept.
    @discardableResult
    func change<T: Sendable>(_ change: @escaping @Sendable (inout ClaudeConfigurations) throws -> T) async throws -> T {
        edits += 1
        let state = archive.state
        let (list, value) = try await Background.run(.userInitiated) {
            Result {
                var list = try ClaudeConfigurations.load(from: state)
                let value = try change(&list)
                try list.save(to: state)
                return (list, value)
            }
        }.get()
        configurations = list
        Task { await refresh() }
        return value
    }

    func remove(_ configuration: ClaudeConfiguration) async throws {
        try await change { try $0.remove(configuration.id) }
        archive.forget(configuration)
        limitFailures[configuration.id] = nil
    }
}

/// Everything one pass reads.
private struct Pass: Sendable {
    var list: Result<ClaudeConfigurations, Error>
    var snapshots: [String: UsageArchive.Snapshot] = [:]
    var running: [String: RunningSession] = [:]
    var accounts: [String: String] = [:]
    var present: Set<String> = []
    var codex: CodexUsage?

    static func read(_ archive: UsageArchive, codex: CodexUsage?) -> Pass {
        var codex = codex
        codex?.scan()
        var pass = Pass(list: Result { try ClaudeConfigurations.load(from: archive.state) }, codex: codex)
        guard let list = try? pass.list.get() else { return pass }
        for configuration in list.all where FileManager.default.fileExists(atPath: configuration.path) {
            pass.present.insert(configuration.id)
            pass.snapshots[configuration.id] = try? archive.snapshot(configuration)
            pass.running.merge(RunningSession.read(configuration)) { $1 }
            pass.accounts[configuration.id] = configuration.account
        }
        return pass
    }
}

/// Blocking file and process work on a thread of its own: it can hold one for seconds, too long for the shared pool.
enum Background {
    static func run<T: Sendable>(_ quality: QualityOfService, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let body: @Sendable () -> Void = { continuation.resume(returning: work()) }
            let thread = Thread(block: body)
            thread.qualityOfService = quality
            thread.start()
        }
    }
}
