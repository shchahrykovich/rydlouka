import Foundation

/// Codex's own session files under `~/.codex`: the tokens of its sessions, and the limits it writes into them while
/// it works. Codex gives no prices, so its sessions have tokens and no cost. Sessions Codex moved into its own
/// database, leaving no file, are not read: that format is internal to Codex.
public struct CodexUsage: Sendable {
    /// The id Usage chooses Codex by. A Claude configuration's id is made of letters and digits, so it never collides.
    public static let configurationID = "~codex"
    public static let standardHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")

    /// What Codex wrote about its limits at one moment.
    public struct Sample: Equatable, Sendable {
        public var at: Date
        public var week: Window?
        public var fiveHours: Window?
    }

    public struct Window: Equatable, Sendable {
        /// 0 to 1.
        public var part: Double
        public var resetsAt: Date
    }

    private struct File: Sendable {
        var size: Int
        var modified: Date
        var session: UsageSession?
        var samples: [Sample]
    }

    public let home: URL
    private var files: [String: File] = [:]
    public private(set) var sessions: [UsageSession] = []
    /// Oldest first.
    public private(set) var samples: [Sample] = []
    /// Codex has a sessions folder on this Mac.
    public private(set) var isPresent = false

    public init(home: URL = standardHome) { self.home = home }

    /// Reads the files that changed since the last scan.
    public mutating func scan(now: Date = Date()) {
        let roots = ["sessions", "archived_sessions"].map { home.appendingPathComponent($0) }
        isPresent = FileManager.default.fileExists(atPath: roots[0].path)
        let names = Self.threadNames(home.appendingPathComponent("session_index.jsonl"))
        var seen: [String: File] = [:]
        for root in roots {
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
            for case let url as URL in walk where url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix("rollout-") {
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = values?.fileSize ?? 0
                let modified = values?.contentModificationDate ?? .distantPast
                if let old = files[url.path], old.size == size, old.modified == modified {
                    seen[url.path] = old
                } else {
                    seen[url.path] = Self.read(url, size: size, modified: modified, names: names, now: now)
                }
            }
        }
        files = seen
        sessions = seen.values.compactMap(\.session).sorted { $0.updatedAt > $1.updatedAt }
        samples = seen.values.flatMap(\.samples).sorted { $0.at < $1.at }
    }

    public func limits(now: Date = Date(), calendar: Calendar = .current) -> CodexLimits? {
        CodexLimits(samples: samples, now: now, calendar: calendar)
    }

    // MARK: - One file

    private static let marks = ["\"session_meta\"", "\"token_count\"", "\"task_started\"", "\"role\":\"user\""].map { Data($0.utf8) }

    private static func read(_ url: URL, size: Int, modified: Date, names: [String: String], now: Date) -> File {
        var file = File(size: size, modified: modified, samples: [])
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return file }
        var meta: [String: Any]?
        var started: Date?
        var last: Date?
        var usage = TokenUsage()
        var prompts = 0
        var title: String?
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let mark = marks.firstIndex(where: { line.range(of: $0) != nil }) else { continue }
            if mark == 3, title != nil { continue }
            guard let record = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let payload = record["payload"] as? [String: Any] else { continue }
            let at = (record["timestamp"] as? String).flatMap(date)
            if let at { last = max(last ?? at, at) }
            switch mark {
            case 0 where record["type"] as? String == "session_meta":
                meta = payload
                started = (payload["timestamp"] as? String).flatMap(date) ?? at
            case 1:
                if let info = payload["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any] {
                    usage = tokens(total, requests: usage.requests + 1)
                }
                if let at, let limits = payload["rate_limits"] as? [String: Any] { file.samples.append(sample(limits, at: at)) }
            case 2:
                prompts += 1
            default:
                title = userText(payload)
            }
        }
        guard let meta, let id = meta["id"] as? String else { return file }
        let directory = meta["cwd"] as? String ?? ""
        file.session = UsageSession(id: id, directory: directory, title: names[id] ?? title ?? "", branch: (meta["git"] as? [String: Any])?["branch"] as? String,
                                    startedAt: started, updatedAt: last ?? modified, active: now.timeIntervalSince(modified) < 120,
                                    prompts: prompts, subagents: 0, usage: usage, costMicros: 0, transcript: url.path, configuration: configurationID)
        return file
    }

    private static func tokens(_ total: [String: Any], requests: Int) -> TokenUsage {
        func count(_ key: String) -> Int { (total[key] as? NSNumber)?.intValue ?? 0 }
        let cached = count("cached_input_tokens")
        return TokenUsage(input: max(0, count("input_tokens") - cached), cacheWrite: count("cache_write_input_tokens"), cacheRead: cached,
                          output: count("output_tokens"), requests: requests)
    }

    private static func sample(_ limits: [String: Any], at: Date) -> Sample {
        var sample = Sample(at: at)
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any], let percent = (window["used_percent"] as? NSNumber)?.doubleValue,
                  let reset = (window["resets_at"] as? NSNumber)?.doubleValue else { continue }
            let found = Window(part: percent / 100, resetsAt: Date(timeIntervalSince1970: reset))
            switch (window["window_minutes"] as? NSNumber)?.intValue {
            case 300: sample.fiveHours = found
            case 10080: sample.week = found
            default: break
            }
        }
        return sample
    }

    /// The first line of the first message the user typed; Codex's own instructions also come as user messages.
    private static func userText(_ payload: [String: Any]) -> String? {
        guard payload["role"] as? String == "user", let content = payload["content"] as? [[String: Any]] else { return nil }
        for part in content {
            guard let text = (part["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  !text.hasPrefix("#"), !text.hasPrefix("<") else { continue }
            return String(text.prefix { $0 != "\n" }.prefix(120))
        }
        return nil
    }

    private static func threadNames(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var names: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let id = entry["id"] as? String, let name = entry["thread_name"] as? String else { continue }
            names[id] = name
        }
        return names
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }
}

/// Codex's limits now, from the last thing it wrote. A window whose reset has passed counts as unused.
public struct CodexLimits: Equatable, Sendable {
    /// When Codex last wrote its limits.
    public var readAt: Date
    public var week: Double
    public var weekResetsAt: Date
    public var fiveHours: Double?
    public var fiveHoursResetsAt: Date?
    /// Today's part of what was left of the week this morning, as for Claude.
    public var today: Double
    /// The part of the week used today.
    public var usedToday: Double
    public var comparison: WeekComparison

    init?(samples: [CodexUsage.Sample], now: Date, calendar: Calendar) {
        let withWeek = samples.filter { $0.week != nil }
        guard let last = withWeek.last, let lastWeek = last.week else { return nil }
        let length = WeekStatus.length
        readAt = last.at
        var reset = lastWeek.resetsAt
        let isOver = reset <= now
        while reset <= now { reset = reset.addingTimeInterval(length) }
        weekResetsAt = reset
        week = isOver ? 0 : lastWeek.part
        if let window = samples.last(where: { $0.fiveHours != nil })?.fiveHours, window.resetsAt > now {
            fiveHours = window.part
            fiveHoursResetsAt = window.resetsAt
        }

        let start = reset.addingTimeInterval(-length)
        // a reset time moves by seconds between two samples of the same week
        func inWeek(_ sample: CodexUsage.Sample, endingAt end: Date) -> Bool {
            abs((sample.week?.resetsAt ?? .distantPast).timeIntervalSince(end)) < 3600
        }
        let thisWeek = withWeek.filter { inWeek($0, endingAt: reset) && $0.at <= now }
        let dayStart = max(calendar.startOfDay(for: now), start)
        let dayEnd = min(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? reset, reset)
        let morning = thisWeek.last { $0.at < dayStart }?.week?.part ?? 0
        usedToday = max(0, week - morning)
        let share = (1 - morning) * dayEnd.timeIntervalSince(dayStart) / max(1, reset.timeIntervalSince(dayStart))
        today = share > 0 ? usedToday / share : usedToday > 0 ? 1 : 0

        func points(_ found: [CodexUsage.Sample], from: Date) -> [WeekComparison.Point] {
            [WeekComparison.Point(hour: 0, part: 0)] + found.map { WeekComparison.Point(hour: $0.at.timeIntervalSince(from) / 3600, part: $0.week?.part ?? 0) }
        }
        let hourNow = now.timeIntervalSince(start) / 3600
        var current = points(thisWeek, from: start)
        current.append(WeekComparison.Point(hour: hourNow, part: week))
        let before = start.addingTimeInterval(-length)
        let lastWeekSamples = withWeek.filter { inWeek($0, endingAt: start) }
        var previous: [WeekComparison.Point] = []
        if !lastWeekSamples.isEmpty {
            previous = points(lastWeekSamples, from: before).filter { $0.hour <= hourNow }
            previous.append(WeekComparison.Point(hour: hourNow, part: previous.last?.part ?? 0))
        }
        comparison = WeekComparison(start: start, current: current, previous: previous, previousTotal: lastWeekSamples.last?.week?.part ?? 0)
    }
}
