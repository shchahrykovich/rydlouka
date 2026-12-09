import Foundation

/// What `claude -p /usage` says about the plan's limits. Its text is written for people and is not a stable format,
/// so a line that is not understood is skipped.
public struct UsageLimits: Codable, Equatable, Sendable {
    public struct Limit: Codable, Equatable, Sendable {
        /// `Current session` or `Current week`.
        public var label: String
        /// The models it covers, such as `all models`.
        public var scope: String?
        public var usedPercent: Double
        public var resetsAt: Date?
    }

    public struct Tip: Codable, Equatable, Sendable {
        public var percent: Int
        public var text: String
    }

    public var limits: [Limit]
    /// What Claude Code says takes the most of the limit in the longest period it reports.
    public var tips: [Tip]
    public var readAt: Date

    public var week: Limit? { limits.first { $0.label == "Current week" && ($0.scope ?? "all models").lowercased() == "all models" } }

    static func parse(_ text: String, now: Date) -> UsageLimits? {
        var limits: [Limit] = []
        var tips: [Tip] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let limit = limit(line, now: now) {
                limits.append(limit)
            } else if line.hasPrefix("Last "), line.contains("·") {
                tips = []
            } else if let percent = line.firstIndex(of: "%"), let value = Int(line[..<percent]) {
                let text = line[line.index(after: percent)...].trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { tips.append(Tip(percent: value, text: text)) }
            }
        }
        return limits.isEmpty ? nil : UsageLimits(limits: limits, tips: tips, readAt: now)
    }

    /// `Current week (all models): 31% used · resets Nov 6 at 5:59pm (Europe/London)`
    private static func limit(_ line: String, now: Date) -> Limit? {
        guard line.hasPrefix("Current "), let colon = line.firstIndex(of: ":") else { return nil }
        var label = String(line[..<colon])
        var scope: String?
        if let open = label.firstIndex(of: "("), label.hasSuffix(")") {
            scope = String(label[label.index(after: open)...].dropLast())
            label = label[..<open].trimmingCharacters(in: .whitespaces)
        }
        let rest = line[line.index(after: colon)...]
        guard let used = rest.range(of: "% used"), let percent = Double(rest[..<used.lowerBound].trimmingCharacters(in: .whitespaces)) else { return nil }
        let reset = rest.range(of: "resets ").map { rest[$0.upperBound...].trimmingCharacters(in: .whitespaces) }
        return Limit(label: label, scope: scope, usedPercent: percent, resetsAt: reset.flatMap { resetDate($0, now: now) })
    }

    /// `Nov 6 at 5:59pm (Europe/London)`, `Nov 6`, `3pm`.
    static func resetDate(_ text: String, now: Date) -> Date? {
        var text = text
        var calendar = Calendar(identifier: .gregorian)
        if let open = text.lastIndex(of: "("), text.hasSuffix(")") {
            if let zone = TimeZone(identifier: String(text[text.index(after: open)...].dropLast())) { calendar.timeZone = zone }
            text = text[..<open].trimmingCharacters(in: .whitespaces)
        }
        var day: Substring?
        var time = text[...]
        if let at = text.range(of: " at ") {
            day = text[..<at.lowerBound]
            time = text[at.upperBound...]
        } else if text.contains(" ") {
            day = text[...]
            time = "12am"
        }
        guard let (hour, minute) = clock(time) else { return nil }
        // 5:59 stands for the minute that ends at 6:00
        let rounding: TimeInterval = minute == 59 ? 60 : 0
        guard let day else {
            return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime)?.addingTimeInterval(rounding)
        }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let words = day.split(separator: " ")
        guard words.count == 2, let month = months.firstIndex(of: words[0].lowercased().prefix(3).description), let date = Int(words[1]) else { return nil }
        let year = calendar.component(.year, from: now)
        return (year - 1 ... year + 1).compactMap { calendar.date(from: DateComponents(year: $0, month: month + 1, day: date, hour: hour, minute: minute)) }
            .filter { $0 > now.addingTimeInterval(-86400) }.min()?.addingTimeInterval(rounding)
    }

    private static func clock(_ text: Substring) -> (hour: Int, minute: Int)? {
        let text = text.lowercased()
        let half = ["am": 0, "pm": 12].first { text.hasSuffix($0.key) }
        let parts = (half == nil ? text[...] : text.dropLast(2)).split(separator: ":").map { Int($0) }
        guard let first = parts.first, var hour = first, parts.count <= 2 else { return nil }
        guard let minute = parts.count == 2 ? parts[1] : 0, (0 ..< 60).contains(minute) else { return nil }
        if let half {
            guard (1 ... 12).contains(hour) else { return nil }
            hour = hour % 12 + half.value
        }
        return (0 ..< 24).contains(hour) ? (hour, minute) : nil
    }
}

/// Asks Claude Code for the limits of one configuration. The answer costs no tokens.
public enum LimitsReader {
    public enum Failure: LocalizedError, Equatable {
        case failed(String)
        case noLimits(String)
        case notFound(String)

        public var errorDescription: String? {
            switch self {
            case let .failed(why): return "Claude Code could not read the limits: \(why)"
            case let .noLimits(text): return text.isEmpty ? "Claude Code showed no limits." : "Claude Code showed no limits: \(text)"
            case let .notFound(command): return "The program \(command) was not found. Choose it in Settings › Claude."
            }
        }
    }

    private static let arguments = "-p --no-session-persistence /usage"
    private static let commandNotFound: Int32 = 127
    private static let installPlaces = ["~/.local/bin/claude", "~/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]

    public static func read(_ configuration: ClaudeConfiguration, timeout: TimeInterval = 90, now: () -> Date = Date.init,
                            environment: [String: String] = ProcessInfo.processInfo.environment) throws -> UsageLimits {
        var missing = ""
        for words in attempts(configuration) {
            let result = try run(words, timeout: timeout, environment: environment)
            if result.status == commandNotFound {
                missing = configuration.command
                continue
            }
            guard result.status == 0 else { throw Failure.failed(TranscriptText.clip(result.message, 200)) }
            guard let limits = UsageLimits.parse(result.output, now: now()) else { throw Failure.noLimits(TranscriptText.clip(result.output, 200)) }
            return limits
        }
        throw Failure.notFound(missing)
    }

    /// An app started from Finder has no PATH from the user's shell, so the login shell runs the command, then the
    /// interactive one, then the places where Claude Code installs itself.
    static func attempts(_ configuration: ClaudeConfiguration) -> [[String]] {
        func both(_ configuration: ClaudeConfiguration) -> [[String]] {
            let command = configuration.shellCommand(arguments, withoutAPIKey: true)
            return [["-l", "-c", command], ["-l", "-i", "-c", command]]
        }
        guard !configuration.command.contains("/") else { return both(configuration) }
        return both(configuration) + installPlaces.filter { FileManager.default.isExecutableFile(atPath: ClaudeConfiguration.expand($0)) }.flatMap { place in
            var installed = configuration
            installed.command = place
            return both(installed)
        }
    }

    private static func run(_ arguments: [String], timeout: TimeInterval, environment: [String: String]) throws -> (status: Int32, output: String, message: String) {
        let process = Process()
        // a session started by another Claude Code would take this run for its child
        process.environment = environment.filter { !$0.key.hasPrefix("CLAUDE") }
        process.executableURL = URL(fileURLWithPath: environment["SHELL"] ?? "/bin/sh")
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.failed(error.localizedDescription) }
        let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        defer { stop.cancel() }
        let message = Collected<Data>()
        let reading = DispatchGroup()
        DispatchQueue.global().async(group: reading) { message.append(errors.fileHandleForReading.readDataToEndOfFile()) }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        reading.wait()
        process.waitUntilExit()
        if process.terminationReason == .uncaughtSignal { throw Failure.failed("it did not answer in \(Int(timeout)) seconds") }
        let text = message.values.map { String(decoding: $0, as: UTF8.self) }.joined()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self), text.isEmpty ? "exit code \(process.terminationStatus)" : text)
    }
}
