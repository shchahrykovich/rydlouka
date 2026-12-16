import Foundation

/// Whole lines about a job or a run.
extension AutomationText {
    /// What a line says about a job, so that the app can color it.
    public enum Tone: Sendable { case plain, good, running, failed, attention }

    /// `[running]`, `[off]`, `next 17:40`.
    public static func next(_ node: AutomationNode, now: Date = Date(), in zone: TimeZone = .current) -> String? {
        if let run = node.activeRun { return "[\(result(run).lowercased())]" }
        if !node.job.enabled { return "[off]" }
        if let monitor = node.monitor { return "[\(monitor.state.rawValue)]" }
        return node.next.map { "next \(when($0, now: now, in: zone))" }
    }

    /// `last yesterday 18:00: Failed: exit code 2`.
    public static func last(_ node: AutomationNode, now: Date = Date(), in zone: TimeZone = .current) -> String? {
        if node.waitsForPermission { return "(waits for the permission to read its secrets)" }
        return node.lastRun.map { "last \(when($0.at, now: now, in: zone)): \(result($0))" }
    }

    /// Everything about a job, one line for each thing that is set.
    public static func details(_ node: AutomationNode, now: Date = Date(), in zone: TimeZone = .current) -> String {
        let job = node.job
        func pairs(_ values: [String: String]) -> String? {
            values.isEmpty ? nil : values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        }
        let rows: [(String, String?)] = [
            ("name", job.id), ("schedule", "\(job.schedule)  (\(node.words))"), ("state", next(node, now: now, in: zone)), ("last", last(node, now: now, in: zone)),
            ("runs", job.kind == .shell ? job.command : "\(job.kind.rawValue): \(job.prompt ?? "")"), ("folder", job.dir), ("list folder", job.folder), ("model", job.model),
            ("permissions", job.permissionMode), ("arguments", job.args.isEmpty ? nil : job.args.joined(separator: " ")),
            ("variables", pairs(job.env)), ("secrets", pairs(job.secretEnv)), ("time limit", node.monitor == nil ? duration(Double(job.timeout)) : nil),
            ("stopped", node.monitor?.message), ("note", job.note.isEmpty ? nil : job.note)
        ]
        return rows.compactMap { name, value in value.map { name.padding(toLength: 12, withPad: " ", startingAt: 0) + $0 } }.joined(separator: "\n")
    }

    /// `deps-check.12  yesterday 18:00  2 min 5 s  Schedule  OK`.
    public static func line(_ run: AutomationRun, now: Date = Date(), in zone: TimeZone = .current) -> String {
        [run.id, when(run.at, now: now, in: zone), run.seconds(now: now).map(duration), trigger(run), result(run)].compactMap { $0 }.joined(separator: "  ")
    }

    // MARK: - The page

    /// What the job itself said about its run.
    public static func note(_ run: AutomationRun) -> String? { run.report?.note.trimmedOrNil }

    public static func tone(_ run: AutomationRun) -> Tone {
        if run.asks != nil { return .attention }
        guard run.status.isFinished else { return run.status == .running ? .running : .plain }
        return run.hasFailed ? .failed : run.status == .succeeded ? .good : .plain
    }

    /// The line under the name of a job in the list: what matters most now.
    public static func summary(_ node: AutomationNode, now: Date = Date(), in zone: TimeZone = .current) -> (text: String, tone: Tone) {
        if node.waitsForPermission { return ("Waits for your OK", .attention) }
        if let run = node.activeRun, node.monitor == nil || run.asks != nil {
            guard run.status == .running, run.asks == nil else { return (result(run), tone(run)) }
            return ("Running for \(duration(run.seconds(now: now) ?? 0))", .running)
        }
        if !node.job.enabled { return ("Off", .plain) }
        if let monitor = node.monitor {
            switch monitor.state {
            case .running: return ("Always running", .plain)
            case .waiting: return ("Starts again soon", .attention)
            case .stopped, .off: return ("Stopped" + (monitor.message.map { ": \($0)" } ?? ""), .failed)
            }
        }
        if let last = node.lastRun, last.hasFailed { return ("Failed \(at(last.at, now: now, in: zone))", .failed) }
        return (capitalized(node.words), .plain)
    }

    /// The right end of the same line: the next time, or how long a monitor has been up.
    public static func time(_ node: AutomationNode, now: Date = Date(), in zone: TimeZone = .current) -> (text: String, tone: Tone) {
        if node.monitor?.state == .running, let run = node.activeRun { return ("Up \(brief(run.seconds(now: now) ?? 0))", .good) }
        if node.activeRun?.status == .running { return ("Running", .running) }
        return (node.job.enabled ? node.next.map { when($0, now: now, in: zone) } ?? "" : "", .plain)
    }

    /// `Monitor`, `Random`, `Once`; nil for a job that repeats at fixed times.
    public static func tag(_ job: AutomationJob) -> String? {
        guard let schedule = try? AutomationSchedule(job.schedule) else { return nil }
        return schedule.isAlways ? "Monitor" : schedule.isRandom ? "Random" : schedule.isOnce ? "Once" : nil
    }

    public static func kind(_ job: AutomationJob) -> String {
        switch job.kind {
        case .shell: "Shell"
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }

    /// `at 14:05`, `yesterday 18:00`, `on Wed 09:00`.
    public static func at(_ date: Date, now: Date = Date(), in zone: TimeZone = .current) -> String {
        let text = when(date, now: now, in: zone)
        if text.first?.isLowercase == true { return text }
        return (text.contains(" ") ? "on " : "at ") + text
    }

    /// `Today`, `Yesterday`, `Tomorrow`, `Tue 8 Dec`.
    public static func day(_ date: Date, now: Date = Date(), in zone: TimeZone = .current) -> String {
        let (time, today) = (WallTime(date, in: zone), WallTime(now, in: zone))
        switch (time.midnight.seconds - today.midnight.seconds) / WallTime.day {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        default: return "\(CronTimes.weekdays[time.weekday].prefix(3)) \(time.day) \(CronTimes.months[time.month - 1].prefix(3))"
        }
    }

    /// What a run printed, without the colors and the cursor moves of a terminal.
    public static func plainLog(_ text: String) -> String {
        TerminalText.strippingEscapes(text).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            // a progress line writes itself again and again; the last one counts
            .map { line in line.lastIndex(of: "\r").map { line[line.index(after: $0)...] } ?? line }
            .joined(separator: "\n")
    }

    public static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// `45s`, `12m`, `3h 5m`, `2d 4h`.
    static func brief(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds)) / 60
        switch minutes {
        case 0: return "\(Int(max(0, seconds)))s"
        case ..<60: return "\(minutes)m"
        case ..<1440: return "\(minutes / 60)h \(minutes % 60)m"
        default: return "\(minutes / 1440)d \(minutes % 1440 / 60)h"
        }
    }
}

extension AutomationText {
    /// The line of a job in a workspace: what is wrong or runs, and the next time. Without a duration, so it stays true between runs.
    public static func row(_ node: AutomationNode, now: Date = Date(), in zone: TimeZone = .current) -> [SessionInfoSpan] {
        let next = node.job.enabled ? node.next.map { "next \(when($0, now: now, in: zone))" } : nil
        let (line, tone) = summary(node, now: now, in: zone)
        switch tone {
        case .running: return [SessionInfoSpan(text: "Running", bold: true)]
        case .attention: return [SessionInfoSpan(text: line, color: .orange)]
        case .failed: return [SessionInfoSpan(text: line, color: .red)] + (next.map { [SessionInfoSpan(text: " · \($0)")] } ?? [])
        case .plain, .good: return [SessionInfoSpan(text: node.monitor == nil ? next.map(capitalized) ?? line : line)]
        }
    }
}
