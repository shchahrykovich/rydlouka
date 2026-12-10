import Foundation

/// The words the app, its command line tool and the chat share about jobs and runs.
public enum AutomationText {
    /// `0.4 s`, `12 s`, `3 min 5 s`, `1 h`.
    public static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 10 { return "\((max(0, seconds) * 10).rounded() / 10) s" }
        let seconds = Int(seconds.rounded())
        if seconds < 60 { return "\(seconds) s" }
        func parts(_ big: Int, _ bigName: String, _ small: Int, _ smallName: String) -> String {
            "\(big) \(bigName)" + (small == 0 ? "" : " \(small) \(smallName)")
        }
        return seconds < 3600 ? parts(seconds / 60, "min", seconds % 60, "s") : parts(seconds / 3600, "h", seconds % 3600 / 60, "min")
    }

    /// `17:40`.
    public static func clock(_ date: Date, in zone: TimeZone = .current) -> String {
        let time = WallTime(date, in: zone)
        return "\(WallTime.padded(time.hour)):\(WallTime.padded(time.minute))"
    }

    /// `2026-12-09 17:40:03`, for logs.
    public static func stamp(_ date: Date = Date(), in zone: TimeZone = .current) -> String { WallTime(date, in: zone).text }

    /// `17:40`, `tomorrow 09:00`, `yesterday 18:00`, `Wed 09:00`, `5 Nov 09:00`.
    public static func when(_ date: Date, now: Date = Date(), in zone: TimeZone = .current) -> String {
        let (time, today) = (WallTime(date, in: zone), WallTime(now, in: zone))
        let clock = clock(date, in: zone)
        switch (time.midnight.seconds - today.midnight.seconds) / WallTime.day {
        case 0: return clock
        case 1: return "tomorrow \(clock)"
        case -1: return "yesterday \(clock)"
        case 2...6: return "\(CronTimes.weekdays[time.weekday].prefix(3)) \(clock)"
        default: return "\(time.day) \(CronTimes.months[time.month - 1].prefix(3)) \(clock)"
        }
    }

    /// `OK`, `Failed: exit code 2`, `Working`, `Waits to start`.
    public static func result(_ run: AutomationRun) -> String {
        let note = run.report?.note.trimmedOrNil
        func because(_ word: String) -> String { (run.message?.trimmedOrNil).map { "\(word): \($0)" } ?? word }
        switch run.status {
        case .queued: return "Waits to start"
        case .running: return run.asks.map { "Waits for your permission: \($0)" } ?? "Running"
        case .succeeded:
            if run.report?.failed == true { return note.map { "Failed: \($0)" } ?? "Reported an error" }
            return note.map { "OK: \($0)" } ?? "OK"
        case .failed:
            guard let code = run.exitCode else { return because("Failed") }
            return note.map { "Failed: \($0)" } ?? "Failed: exit code \(code)"
        case .timedOut: return "Stopped at its time limit"
        case .canceled: return run.message == canceled ? "Stopped by you" : because("Stopped")
        case .skipped: return because("Not started")
        }
    }

    /// The message of a run that the user stopped.
    public static let canceled = "canceled"

    /// Who started a run, in one word or two.
    public static func trigger(_ run: AutomationRun) -> String {
        switch run.trigger {
        case .schedule: "Schedule"
        case .catchUp: "Caught up"
        case .manual: "By hand"
        case .early: "Early"
        case .restart: "Restart"
        }
    }

    /// `7 jobs · 1 always on · 1 running · next: ci-flake-watch, 17:40`.
    public static func summary(_ status: AutomationStatus, now: Date = Date(), in zone: TimeZone = .current) -> String {
        var parts = [count(status.jobs, "job")]
        if status.monitors > 0 { parts.append("\(status.monitors) always on") }
        if status.running > 0 { parts.append("\(status.running) running") }
        if status.paused {
            parts.append("paused")
        } else if let job = status.nextJob, let next = status.nextRun {
            parts.append("next: \(job), \(when(Date(timeIntervalSince1970: next), now: now, in: zone))")
        }
        return parts.joined(separator: " · ")
    }

    public static func count(_ count: Int, _ what: String) -> String { "\(count) \(what)\(count == 1 ? "" : "s")" }

    /// `173 runs, all OK`, `12 runs, 2 failed`.
    public static func count(of runs: Int, failed: Int) -> String {
        "\(count(runs, "run")), \(failed == 0 ? "all OK" : "\(failed) failed")"
    }

    /// The command that gives a secret its value, for a terminal.
    public static func setCommand(_ secret: String) -> String { "\(ForkBranding.cliName) automation secret set \(secret)" }
}
