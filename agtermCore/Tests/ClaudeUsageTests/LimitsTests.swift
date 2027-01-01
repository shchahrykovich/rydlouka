import Foundation
import Testing
@testable import ClaudeUsage

private func date(_ text: String) -> Date { TranscriptText.date(text)! }

private let london: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London")!
    return calendar
}()

struct LimitsTests {
    private static let text = """
    You are currently using your subscription to power your Claude Code usage

    Current session: 12% used · resets 3pm (Europe/London)
    Current week (all models): 31% used · resets Nov 6 at 5:59pm (Europe/London)
    Current week (Opus): 4.5% used

    What's contributing to your limits usage?
    Last 24h · 10 requests
    80% of your usage came from one session
    Last 7d · 100 requests
    62% of your usage was at >150k context
    Top skills: a 3%
    """

    @Test func readsLimitsAndTheTipsOfTheLongestPeriod() throws {
        let limits = try #require(UsageLimits.parse(Self.text, now: date("2026-11-02T10:00:00Z")))
        #expect(limits.limits.map(\.usedPercent) == [12, 31, 4.5])
        #expect(limits.limits[0].resetsAt == date("2026-11-02T15:00:00Z"))
        #expect(limits.week?.resetsAt == date("2026-11-06T18:00:00Z"))
        #expect(limits.limits[2].scope == "Opus")
        #expect(limits.others(now: date("2026-11-02T10:00:00Z")).map(\.usedPercent) == [12, 4.5])
        #expect(limits.others(now: date("2026-11-02T15:30:00Z")).map(\.usedPercent) == [4.5], "a session that is over is not shown as used")
        #expect(limits.tips == [.init(percent: 62, text: "of your usage was at >150k context")])
        #expect(UsageLimits.parse("Total cost: $0.00", now: Date()) == nil)
    }

    @Test(arguments: [("Jan 2 at 9am (UTC)", "2027-01-02T09:00:00Z"), ("11pm (UTC)", "2026-12-30T23:00:00Z"), ("Dec 31 (UTC)", "2026-12-31T00:00:00Z"),
                      ("14:30 (UTC)", "2026-12-30T14:30:00Z"), ("Jan 5, 2027 at 7:59pm (UTC)", "2027-01-05T20:00:00Z")])
    func resetDates(_ text: String, _ expected: String) {
        #expect(UsageLimits.resetDate(text, now: date("2026-12-30T12:00:00Z")) == date(expected))
        #expect(UsageLimits.resetDate("soon", now: Date()) == nil)
    }

    /// $10 in each hour given, Unix time / 3600.
    private func costs(_ hours: String...) -> [Int: Int] {
        Dictionary(uniqueKeysWithValues: hours.map { (Int(date($0).timeIntervalSince1970) / 3600, 10_000_000) })
    }

    @Test func todayGetsItsPartOfWhatIsLeft() throws {
        let now = date("2026-11-03T12:30:00Z")
        let costs = costs("2026-10-29T10:00:00Z", "2026-10-31T09:00:00Z", "2026-11-03T09:00:00Z", "2026-11-03T12:00:00Z")
        let limits = try #require(UsageLimits.parse("Current week: 30% used · resets Nov 6 at 12am (Europe/London)", now: now))
        let plan = PlanState.updated(nil, with: limits, costs: costs)
        #expect(plan.weekMicros == 100_000_000)
        let week = try #require(WeekStatus(plan, costs: costs, now: now, calendar: london))
        #expect((week.start, week.end) == (date("2026-10-30T00:00:00Z"), date("2026-11-06T00:00:00Z")))
        #expect(week.usedMicros == 30_000_000)
        #expect(week.todayMicros == 20_000_000)
        #expect(week.days.map(\.costMicros) == [0, 10_000_000, 0, 0, 20_000_000, 0, 0])
        // $90 were left for the last three days
        #expect(week.todayLimitMicros == 30_000_000)
        #expect(abs(week.todayPart - 2.0 / 3) < 0.001)
        #expect(!week.todayIsNearlyUsed)
    }

    @Test func theNextWeekStartsByItself() throws {
        let limits = try #require(UsageLimits.parse("Current week: 50% used · resets Nov 6 at 12am (UTC)", now: date("2026-11-05T00:00:00Z")))
        let costs = costs("2026-11-04T10:00:00Z", "2026-11-07T10:00:00Z")
        let week = try #require(WeekStatus(PlanState(limits: limits, weekMicros: 20_000_000), costs: costs, now: date("2026-11-08T00:00:00Z"), calendar: london))
        #expect(week.start == date("2026-11-06T00:00:00Z"))
        #expect(week.usedPart == 0.5)
    }

    @Test func aWeekUsedOutsideThisMacIsNotShownFromTheSessionsHere() throws {
        func reading(_ percent: Double) -> UsageLimits {
            UsageLimits(limits: [.init(label: "Current week", usedPercent: percent, resetsAt: date("2026-11-06T00:00:00Z"))], tips: [],
                        readAt: date("2026-11-02T10:30:00Z"))
        }
        let now = date("2026-11-02T10:45:00Z")
        let known = PlanState(limits: reading(0), weekMicros: 20_000_000)
        #expect(WeekStatus(.updated(known, with: reading(20), costs: [:]), costs: [:], now: now, calendar: london) == nil)
        #expect(WeekStatus(.updated(known, with: reading(3), costs: [:]), costs: [:], now: now, calendar: london) == nil)
        #expect(WeekStatus(.updated(known, with: reading(0), costs: [:]), costs: [:], now: now, calendar: london)?.usedMicros == 0)

        let here = [Int(date("2026-11-02T10:00:00Z").timeIntervalSince1970) / 3600: 2_000_000]
        let plan = PlanState.updated(known, with: reading(10), costs: here)
        let later = here.mapValues { $0 * 4 }
        #expect(WeekStatus(plan, costs: later, now: now, calendar: london)?.usedPart == 0.4, "work after the reading counts at once")

        let cents = here.mapValues { _ in 5000 }
        #expect(PlanState.updated(nil, with: reading(1), costs: cents).weekMicros == nil, "a few cents do not tell the size of a week")
    }

    @Test func aSmallPercentageKeepsTheKnownWeek() throws {
        let now = date("2026-11-02T10:00:00Z")
        let limits = try #require(UsageLimits.parse("Current week: 2% used · resets Nov 6 at 12am (UTC)", now: now))
        let costs = costs("2026-11-01T10:00:00Z")
        #expect(PlanState.updated(PlanState(limits: limits, weekMicros: 20_000_000), with: limits, costs: costs).weekMicros == 20_000_000)
        #expect(PlanState.updated(nil, with: limits, costs: costs).weekMicros == 500_000_000)
    }

    @Test func anEmptyLimitNeverDividesByZero() {
        var week = WeekStatus(PlanState(limits: UsageLimits(limits: [.init(label: "Current week", usedPercent: 100, resetsAt: date("2026-11-06T00:00:00Z"))], tips: [], readAt: Date()),
                                        weekMicros: 10_000_000), costs: costs("2026-11-01T10:00:00Z"), now: date("2026-11-02T10:00:00Z"), calendar: london)
        #expect(week?.todayLimitMicros == 0)
        #expect(week?.todayPart == 1)
        week?.weekMicros = 20_000_000
        #expect(week?.todayPart == 0)
    }
}

/// A folder with a stand-in for `claude`.
private final class Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("claude config \(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }

    func program(_ body: String) throws -> String {
        let file = root.appendingPathComponent("claude")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    func folder(_ name: String, files: [String: String] = [:]) throws -> String {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (file, text) in files {
            let path = folder.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: path)
        }
        return folder.path
    }
}

struct LimitsReaderTests {
    private let environment = ["SHELL": "/bin/sh", "HOME": "/", "PATH": "/usr/bin:/bin", "ANTHROPIC_API_KEY": "k", "CLAUDECODE": "1", "CLAUDE_CONFIG_DIR": "/elsewhere"]

    @Test func runsWithItsFolderAndWithoutTheAPIKey() throws {
        let fixture = try Fixture()
        let folder = try fixture.folder("books")
        let program = try fixture.program("""
        [ "$CLAUDE_CONFIG_DIR" = "\(folder)" ] && [ -z "$ANTHROPIC_API_KEY$CLAUDECODE" ] && [ "$*" = "-p --no-session-persistence /usage" ] || exit 3
        echo "Current week (all models): 31% used"
        """)
        let books = ClaudeConfiguration(id: "books", name: "Books", folder: folder, command: program)
        #expect(try LimitsReader.read(books, environment: environment).week?.usedPercent == 31)
    }

    @Test func defaultUnsetsTheFolder() throws {
        let fixture = try Fixture()
        var standard = ClaudeConfiguration.standard
        standard.command = try fixture.program(#"[ -z "${CLAUDE_CONFIG_DIR+set}" ] && echo "Current week: 5% used""#)
        #expect(try LimitsReader.read(standard, environment: environment).week?.usedPercent == 5)
    }

    @Test func saysWhyItFailed() throws {
        let fixture = try Fixture()
        var configuration = ClaudeConfiguration.standard
        configuration.command = try fixture.program("echo 'not logged in' >&2; exit 1")
        #expect(throws: LimitsReader.Failure.failed("not logged in")) { try LimitsReader.read(configuration, environment: environment) }
        configuration.command = try fixture.program("echo 'Total cost: $0'")
        #expect(throws: LimitsReader.Failure.noLimits("Total cost: $0")) { try LimitsReader.read(configuration, environment: environment) }
        configuration.command = fixture.root.path + "/missing"
        #expect(throws: LimitsReader.Failure.notFound(configuration.command)) { try LimitsReader.read(configuration, environment: environment) }
    }
}

struct ConfigurationTests {
    @Test func savesAndLoadsWithDefaultFirst() throws {
        let fixture = try Fixture()
        #expect(try ClaudeConfigurations.load(from: fixture.root) == ClaudeConfigurations())
        var list = ClaudeConfigurations()
        let books = try list.add(name: " Books ", folder: fixture.folder("b"))
        list.newSession = books.id
        try list.save(to: fixture.root)
        let loaded = try ClaudeConfigurations.load(from: fixture.root)
        #expect(loaded == list)
        #expect(loaded.all.map(\.name) == ["Default", "Books"])
        #expect(loaded.forNewSession.id == "books")
        try Data("broken".utf8).write(to: fixture.root.appendingPathComponent("claude.json"))
        #expect(throws: ClaudeConfigurations.Failure.self) { try ClaudeConfigurations.load(from: fixture.root) }
    }

    @Test func refusesTwoOfTheSame() throws {
        let fixture = try Fixture()
        let folder = try fixture.folder("b")
        var list = ClaudeConfigurations()
        try list.add(name: "Books", folder: folder)
        #expect(throws: ClaudeConfigurations.Failure.nameTaken("Books")) { try list.add(name: "books", folder: fixture.folder("c")) }
        #expect(throws: ClaudeConfigurations.Failure.folderTaken("Books")) { try list.add(name: "Other", folder: folder + "/") }
        #expect(throws: ClaudeConfigurations.Failure.folderTaken("Default")) { try list.add(name: "Other", folder: "~/.claude") }
        #expect(throws: ClaudeConfigurations.Failure.folderMissing(folder + "/no")) { try list.add(name: "Other", folder: folder + "/no") }
        #expect(throws: ClaudeConfigurations.Failure.noName) { try list.add(name: " ", folder: folder) }
        #expect(throws: ClaudeConfigurations.Failure.noFolder) { try list.add(name: "Other", folder: "relative") }
    }

    @Test func createsAFolderWithoutLoginAndSessions() throws {
        let fixture = try Fixture()
        var list = ClaudeConfigurations()
        var standard = list.all[0]
        standard.folder = try fixture.folder("main", files: ["settings.json": "{}", "CLAUDE.md": "rules", "skills/a/SKILL.md": "a", ".claude.json": "login", "projects/-p/s.jsonl": "x"])
        try list.update(standard)
        let path = fixture.root.path + "/new"
        try list.create(name: "Work", folder: path, copying: [.settings, .skills])
        #expect(try FileManager.default.subpathsOfDirectory(atPath: path).sorted() == ["settings.json", "skills", "skills/a", "skills/a/SKILL.md"])
        #expect(throws: ClaudeConfigurations.Failure.folderExists(fixture.root.path + "/main/skills")) {
            try list.create(name: "Again", folder: fixture.root.path + "/main/skills", copying: [])
        }
    }

    @Test func removeKeepsTheFolder() throws {
        let fixture = try Fixture()
        var list = ClaudeConfigurations()
        let books = try list.add(name: "Books", folder: fixture.folder("b"))
        list.newSession = books.id
        try list.remove(books.id)
        #expect(list == ClaudeConfigurations())
        #expect(FileManager.default.fileExists(atPath: books.path))
        #expect(throws: ClaudeConfigurations.Failure.defaultStays) { try list.remove("default") }
    }

    @Test func launchCommands() throws {
        var books = ClaudeConfiguration(id: "books", name: "Books", folder: "/Users/me/my books", arguments: "--model opus")
        #expect(books.launchCommand() == "env CLAUDE_CONFIG_DIR='/Users/me/my books' claude --model opus")
        #expect(books.launchCommand(adding: ["/p/a", "/p/it's b"]).hasSuffix(#"claude --model opus --add-dir /p/a --add-dir '/p/it'\''s b'"#))
        books.folder = "/b"
        books.arguments = ""
        #expect(books.launchCommand() == "env CLAUDE_CONFIG_DIR=/b claude")
        #expect(ClaudeConfiguration.standard.launchCommand() == "env -u CLAUDE_CONFIG_DIR claude")
        #expect(ClaudeConfiguration.standard.resumeCommand("a-1") == "env -u CLAUDE_CONFIG_DIR claude --resume a-1")
        #expect(ClaudeConfiguration.terminalCommand("env 'a b'", in: "/w", shell: "/bin/zsh").hasPrefix("/bin/zsh +m -lic 'exec /bin/sh -c "))
        #expect(ClaudeConfiguration.terminalCommand("env", in: "/w", shell: "/opt/fish") == #"/opt/fish -lic 'exec /bin/sh -c '\''cd /w && exec env'\'''"#)
        #expect(ClaudeConfigurations.suggestedFolder(for: "Мои Книги 2") == "~/.claude-moi-knigi-2")
        #expect(ClaudeConfigurations.suggestedFolder(for: "!") == "~/.claude-configuration")
    }

    @Test func readsTheAccount() throws {
        let fixture = try Fixture()
        let folder = try fixture.folder("b", files: [".claude.json": #"{"oauthAccount":{"emailAddress":"me@example.com"},"other":1}"#])
        #expect(ClaudeConfiguration(id: "b", name: "B", folder: folder).account == "me@example.com")
        #expect(try ClaudeConfiguration(id: "c", name: "C", folder: fixture.folder("c")).account == nil)
    }
}

struct RunningSessionTests {
    @Test func readsTheStateOfLiveProcesses() throws {
        let fixture = try Fixture()
        let folder = try fixture.folder("b", files: [
            "sessions/1.json": #"{"pid":1,"sessionId":"a","status":"busy","updatedAt":1}"#,
            "sessions/2.json": #"{"pid":2,"sessionId":"b","status":"waiting"}"#,
            "sessions/3.json": #"{"pid":3,"sessionId":"c","status":"idle"}"#,
            "sessions/4.json": #"{"pid":4,"sessionId":"d","status":"busy"}"#,
            "sessions/5.json": #"{"pid":5,"sessionId":"a","status":"idle","updatedAt":2}"#,
            "sessions/6.json": "broken", "sessions/1.key": "k",
        ])
        let running = RunningSession.read(ClaudeConfiguration(id: "b", name: "B", folder: folder)) { $0 != 4 }
        #expect(running.mapValues(\.state) == ["a": .idle, "b": .waiting, "c": .idle])
        #expect(running["a"]?.process == 5)
        #expect(try RunningSession.read(ClaudeConfiguration(id: "c", name: "C", folder: fixture.folder("c"))).isEmpty)
    }
}

struct UsageArchiveTests {
    @Test func limitsStayBetweenReadings() throws {
        let fixture = try Fixture()
        let folder = try fixture.folder("b", files: ["projects/-p/s.jsonl": Line.answer("a", input: 1_000_000, at: "2026-11-02T10:00:00Z") + "\n"])
        let archive = UsageArchive(state: fixture.root)
        let configuration = ClaudeConfiguration(id: "b", name: "B", folder: folder)
        let now = date("2026-11-02T11:00:00Z")
        #expect(try archive.snapshot(configuration, now: now).week(now: now) == nil)
        let limits = try #require(UsageLimits.parse("Current week: 10% used · resets Nov 6 at 12am (UTC)", now: now))
        _ = try archive.keep(limits, of: configuration)
        let snapshot = try archive.snapshot(configuration, now: now)
        #expect(snapshot.week(now: now)?.weekMicros == 40_000_000)
        #expect(snapshot.sessions.map(\.configuration) == ["b"])
        archive.forget(configuration)
        #expect(try archive.snapshot(configuration, now: now).plan == nil)
    }

    @Test func periodsAreWholeDays() {
        let now = date("2026-11-02T10:00:00Z")
        #expect(UsagePeriod.today.start(now: now, calendar: london) == date("2026-11-02T00:00:00Z"))
        #expect(UsagePeriod.week.start(now: now, calendar: london) == date("2026-10-27T00:00:00Z"))
    }

    @Test func readsCodexSessionFilesAsCodexWritesThem() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("sessions/2026/12/02")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let weekReset = Int(date("2026-12-05T00:00:00Z").timeIntervalSince1970)
        let fiveReset = Int(date("2026-12-02T14:00:00Z").timeIntervalSince1970)
        func tokens(_ at: String, week: Int, five: Int) -> String {
            #"{"timestamp":"\#(at)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"#
                + #""output_tokens":50,"reasoning_output_tokens":10,"total_tokens":1050}},"rate_limits":{"limit_id":"codex","#
                + #""primary":{"used_percent":\#(five).0,"window_minutes":300,"resets_at":\#(fiveReset)},"#
                + #""secondary":{"used_percent":\#(week).0,"window_minutes":10080,"resets_at":\#(weekReset)}}}}"#
        }
        let lines = [
            #"{"timestamp":"2026-12-01T19:59:00.000Z","type":"session_meta","payload":{"id":"s1","timestamp":"2026-12-01T19:59:00.000Z","cwd":"/work/app","#
                + #""git":{"branch":"main"}}}"#,
            #"{"timestamp":"2026-12-01T19:59:01.000Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            tokens("2026-12-01T20:00:00.000Z", week: 30, five: 10),
            tokens("2026-12-02T10:00:00.000Z", week: 40, five: 50),
        ]
        try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("rollout-2026-12-01T19-59-00-s1.jsonl"), atomically: true, encoding: .utf8)
        try #"{"id":"s1","thread_name":"Fix the build"}"#.write(to: home.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)

        var codex = CodexUsage(home: home)
        codex.scan(now: date("2026-12-02T12:00:00Z"))
        let session = try #require(codex.sessions.first)
        #expect(session.title == "Fix the build")
        #expect(session.usage.input == 400 && session.usage.cacheRead == 600 && session.usage.output == 50)

        let limits = try #require(codex.limits(now: date("2026-12-02T12:00:00Z"), calendar: london))
        #expect(limits.week == 0.4 && limits.fiveHours == 0.5)
        #expect(abs(limits.usedToday - 0.1) < 1e-9)
        // today's share of what was left this morning: 70% over the 3 days to the reset
        #expect(abs(limits.today - 0.1 / (0.7 / 3)) < 1e-9)

        let afterReset = try #require(codex.limits(now: date("2026-12-05T01:00:00Z"), calendar: london))
        #expect(afterReset.week == 0 && afterReset.fiveHours == nil)
        #expect(afterReset.weekResetsAt == date("2026-12-12T00:00:00Z"))
    }
}
