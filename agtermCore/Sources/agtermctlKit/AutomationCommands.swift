#if os(macOS)
import ArgumentParser
import Foundation
import agtermCore

/// A command about automations. The app answers it; while the app is closed, its background program does.
protocol AutomationRequestCommand: RequestCommand {
    func command() throws -> AutomationCommand
    /// The reply for a person.
    func text(_ reply: AutomationReply) -> String
}

extension AutomationRequestCommand {
    func text(_ reply: AutomationReply) -> String { "ok" }

    func makeRequest() throws -> ControlRequest { try command().request }

    func send(_ command: AutomationCommand) throws -> SocketReply {
        let path = options.socketPath()
        do {
            return try SocketClient(path: path).send(command.request)
        } catch let error as SocketClientError where error.connectErrno != nil {
            let background = AutomationPlace.socket(besideControl: path)
            guard let reply = try? SocketClient(path: background).send(command.request) else { throw error }
            return reply
        }
    }

    public func run() throws { try show(send(try command())) }

    func show(_ reply: SocketReply) throws {
        if reply.response.ok, !options.json, let automation = reply.response.result?.automation {
            print(text(automation))
        } else {
            SocketClient.printResponse(reply, json: options.json)
        }
        if !reply.response.ok { throw ExitCode.failure }
    }
}

/// What a job is made of. An option that is not given changes nothing.
struct JobOptions: ParsableArguments {
    @Option(name: .long, help: """
    When it runs: five cron fields ('0 9 * * wed'), @hourly, @daily, @weekly, '@at 2026-11-05 09:00', '@in 20m', \
    '@random 4/day gap 3h 09:00-21:00', or @always for a program that is kept running.
    """)
    var schedule: String?
    @Option(name: .long, help: "Run this command with your shell.") var shell: String?
    @Option(name: .long, help: "Give this prompt to Claude Code.") var claude: String?
    @Option(name: .long, help: "Give this prompt to Codex.") var codex: String?
    @Option(name: .long, help: "Give Claude Code the prompt in this text file; - is the standard input.") var claudeFile: String?
    @Option(name: .long, help: "Give Codex the prompt in this text file; - is the standard input.") var codexFile: String?
    @Option(name: .long, help: "The model of claude or codex, for example opus.") var model: String?
    @Option(name: .long, help: "The permission mode of Claude Code, for example acceptEdits.") var permissionMode: String?
    @Option(name: .customLong("arg"), parsing: .unconditionalSingleValue, help: "One more argument for claude or codex, for example --arg=--full-auto. Repeatable; they replace the old ones.")
    var arguments: [String] = []
    @Option(name: .long, help: "The folder it runs in (default: the current one).") var dir: String?
    @Option(name: .customLong("env"), help: "NAME=VALUE, a plain variable; NAME= removes it. Repeatable.") var variables: [String] = []
    @Option(name: .customLong("secret"), help: "NAME=SECRET, a variable with the value of a secret; NAME= removes it. Repeatable.") var secrets: [String] = []
    @Option(name: .long, help: "The time limit of a run, for example 30m (default: 1h).") var timeout: String?
    @Option(name: .long, help: "Run once when the Mac wakes after a time it missed: true or false (default: true).") var catchUp: Bool?
    @Option(name: .long, help: "A monitor starts again when its run ends: always, failure or success.") var restart: String?
    @Option(name: .long, help: "The most restarts in a row.") var maxRestarts: Int?
    @Option(name: .long, help: "The wait before the first restart, for example 10s. It doubles each time.") var restartDelay: String?
    @Option(name: .customLong("stop-code"), help: "An exit code after which a monitor stays stopped. Repeatable.") var stopCodes: [Int32] = []
    @Option(name: .long, help: "Why the job exists.") var note: String?

    func apply(to job: inout AutomationJob, directory: String = FileManager.default.currentDirectoryPath) throws {
        if let schedule { job.schedule = schedule }
        try applyWork(to: &job)
        if let model { job.model = model.isEmpty ? nil : model }
        if let permissionMode { job.permissionMode = permissionMode.isEmpty ? nil : permissionMode }
        if !arguments.isEmpty { job.args = arguments }
        if let dir {
            job.dir = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
                .standardizedFileURL.path
        }
        try variables.forEach { try Self.set($0, in: &job.env) }
        try secrets.forEach { try Self.set($0, in: &job.secretEnv) }
        if let timeout { job.timeout = try Self.seconds(timeout, "--timeout") }
        if let catchUp { job.catchUp = catchUp }
        if let note { job.note = note }
        try applyRestart(to: &job)
        do { _ = try AutomationSchedule(AutomationSchedule.resolved(job.schedule, now: Date())) } catch let error as AutomationError {
            throw ValidationError(error.message)
        }
    }

    /// A long prompt in a command is more than an agent's permission check reads, so it comes from a file.
    var givesWork: Bool { [shell, claude, codex, claudeFile, codexFile].contains { $0 != nil } }

    private func applyWork(to job: inout AutomationJob) throws {
        let given = try [(AutomationJob.Kind.shell, shell), (.claude, claude), (.codex, codex),
                         (.claude, claudeFile.map(Self.prompt)), (.codex, codexFile.map(Self.prompt))].compactMap { kind, text in text.map { (kind, $0) } }
        guard given.count <= 1 else { throw ValidationError("give one of --shell, --claude, --codex, --claude-file and --codex-file") }
        guard let (kind, text) = given.first else { return }
        if job.kind != kind { (job.model, job.permissionMode, job.args) = (nil, nil, []) }
        job.kind = kind
        (job.command, job.prompt) = kind == .shell ? (text, nil) : (nil, text)
    }

    private func applyRestart(to job: inout AutomationJob) throws {
        guard restart != nil || maxRestarts != nil || restartDelay != nil || !stopCodes.isEmpty else { return }
        var rule = job.restart ?? AutomationRestart()
        if let restart {
            guard let condition = AutomationRestart.Condition(rawValue: restart) else { throw ValidationError("--restart takes always, failure or success") }
            rule.on = condition
        }
        if let maxRestarts { rule.max = maxRestarts }
        if let restartDelay { rule.delay = try Self.seconds(restartDelay, "--restart-delay") }
        if !stopCodes.isEmpty { rule.stopCodes = stopCodes }
        job.restart = rule
    }

    private static func prompt(_ file: String) throws -> String {
        let data: Data
        do {
            data = try file == "-" ? FileHandle.standardInput.readToEnd() ?? Data() : Data(contentsOf: URL(fileURLWithPath: (file as NSString).expandingTildeInPath))
        } catch { throw ValidationError("cannot read \(file): \(error.localizedDescription)") }
        guard let text = String(data: data, encoding: .utf8) else { throw ValidationError("\(file) is not UTF-8 text") }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ValidationError("\(file) is empty") }
        return text
    }

    private static func set(_ text: String, in variables: inout [String: String]) throws {
        let parts = text.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { throw ValidationError("\"\(text)\" must be NAME=VALUE") }
        variables[String(parts[0])] = parts[1].isEmpty ? nil : String(parts[1])
    }

    private static func seconds(_ text: String, _ option: String) throws -> Int {
        guard let seconds = Int(text) ?? AutomationSchedule.seconds(text) else { throw ValidationError("\(option) takes a time like 45s, 30m or 2h") }
        return seconds
    }
}

struct AutomationCommands: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "automation",
        abstract: "Jobs on a timer: shell commands, Claude Code and Codex.",
        discussion: "A job has a name, such as weekly-deps-check; in the common chat the user asks it as @weekly-deps-check. Jobs run on "
            + "this Mac, also while the app is closed, and a run that the Mac slept through is caught up once.",
        subcommands: [List.self, Get.self, Add.self, Edit.self, Remove.self, Enable.self, Disable.self, Run.self, Cancel.self, Runs.self, Log.self,
                      Session.self, Preview.self, Status.self, Pause.self, Resume.self, Set.self, Secret.self, Message.self, Report.self, Icon.self, Folder.self]
    )

    struct List: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "List the jobs: schedule, last result and next time.")
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .list }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.list(reply) }
    }

    struct Get: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Show one job.")
        @Argument(help: "The name of the job.") var job: String
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .get(job) }
        func text(_ reply: AutomationReply) -> String { reply.jobs?.first.map { AutomationText.details($0) } ?? "" }
    }

    struct Add: AutomationRequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add a job.",
            discussion: """
            automation add weekly-deps-check --schedule '0 9 * * wed' --claude 'Check the dependencies, and open a pull request' --model opus
            automation add sync --schedule '*/5 * * * *' --shell './sync.sh' --secret GH_TOKEN=github-token
            automation add web --schedule @always --shell 'npm start'
            automation add release --schedule '@at 2026-11-05 09:00' --shell './release.sh'

            An agent starts without any memory of the conversation that made the job, so its prompt must say everything. \
            Nobody sits beside it: a tool that needs a permission waits for the user. \
            Keys and tokens belong in --secret, never in a prompt or --env. Try a schedule with automation preview.
            """)
        @Argument(help: "The name: a-z, 0-9 and '-'.") var name: String?
        @Option(name: .long, help: "Read the job from a JSON file, as automation get --json prints one; - is the standard input. Options change it.") var file: String?
        @Flag(name: .long, help: "Change the job that has the name already.") var replace = false
        @Flag(name: .long, help: "Save it without starting its schedule.") var disabled = false
        @Option(name: .long, help: "An SVG or PNG for the job in the Automations view, as automation icon sets it.") var icon: String?
        @Option(name: .long, help: "The folder of the Automations list to show it in, as automation folder sets it.") var folder: String?
        @OptionGroup var job: JobOptions
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard file != nil || name != nil else { throw ValidationError("give the job a name") }
            guard file != nil || job.schedule != nil else { throw ValidationError("give a --schedule") }
            guard file != nil || job.givesWork else { throw ValidationError("give --shell, --claude, --codex, --claude-file or --codex-file") }
        }

        func command() throws -> AutomationCommand { .add(try build(), replace: replace) }

        func run() throws {
            let image = try icon.map { try IconRequestOptions.image($0) }
            let folder = try self.folder.map { try Folder.checked($0) }
            let job = try build()
            var reply = try send(.add(job, replace: replace))
            if let image, reply.response.ok {
                let iconReply = try send(.icon(job.id, RowIconRequest(image: image)))
                if !iconReply.response.ok { reply = iconReply }
            }
            if let folder, reply.response.ok {
                let folderReply = try send(.folder(job.id, folder))
                if !folderReply.response.ok { reply = folderReply }
            }
            try show(reply)
        }

        func build(directory: String = FileManager.default.currentDirectoryPath) throws -> AutomationJob {
            var new = try file.map(Self.read) ?? AutomationJob(id: name ?? "", schedule: "", kind: .shell, dir: directory)
            if let name { new.id = name }
            try job.apply(to: &new, directory: directory)
            if disabled { new.enabled = false }
            return new
        }

        private static func read(_ file: String) throws -> AutomationJob {
            let data = file == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: URL(fileURLWithPath: (file as NSString).expandingTildeInPath))
            do { return try JSONDecoder().decode(AutomationJob.self, from: data) } catch {
                throw ValidationError("the file is not a job: \(ControlWire.invalidRequestMessage(error))")
            }
        }

        func text(_ reply: AutomationReply) -> String { AutomationFormatter.saved(reply) }
    }

    struct Edit: AutomationRequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change what the options name; everything else stays.",
            discussion: "automation edit sync --schedule '*/10 * * * *'")
        @Argument(help: "The name of the job.") var name: String
        @OptionGroup var job: JobOptions
        @OptionGroup var options: BasicOptions

        func command() -> AutomationCommand { .get(name) }

        func run() throws {
            let reply = try send(.get(name))
            guard var changed = reply.response.result?.automation?.jobs?.first?.job else { return try show(reply) }
            try job.apply(to: &changed)
            try show(send(.add(changed, replace: true)))
        }

        func text(_ reply: AutomationReply) -> String { AutomationFormatter.saved(reply) }
    }

    struct Icon: AutomationRequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Give a job an image in the Automations view, or take it away.",
            discussion: """
            automation icon weekly-deps-check set rust.svg
            automation icon weekly-deps-check set rust-dark.svg --theme dark
            automation icon weekly-deps-check clear

            An SVG or PNG file, or - for the standard input; a large PNG is scaled down. Without --theme the image is for both themes. \
            The icon stays when the job is changed or replaced.
            """)
        @Argument(help: "The name of the job.") var job: String
        @OptionGroup var icon: IconRequestOptions
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard icon.state == nil else { throw ValidationError("a job's icon has no --state") }
        }

        func command() throws -> AutomationCommand {
            switch RowIconRequest.parse(try icon.args(), command: "automation icon") {
            case .success(let request): return .icon(job, request)
            case .failure(let rejection): throw ValidationError(rejection.message)
            }
        }
    }

    struct Folder: AutomationRequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show a job in a folder of the Automations list, or take it out.",
            discussion: """
            automation folder apple-books-charts Books
            automation folder apple-books-charts --none

            A folder is a name in the list, not the folder the job runs in. It exists while a job is in it, \
            and it stays when the job is changed or replaced.
            """)
        @Argument(help: "The name of the job.") var job: String
        @Argument(help: "The name of the folder.") var folder: String?
        @Flag(name: .long, help: "Take the job out of its folder.") var none = false
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard (folder == nil) == none else { throw ValidationError("give a folder name or --none") }
        }

        func command() throws -> AutomationCommand { .folder(job, try folder.map(Self.checked)) }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.list(reply) }

        static func checked(_ name: String) throws -> String {
            do {
                guard let name = try AutomationJob.checked(folder: name) else { throw ValidationError("the folder name is empty") }
                return name
            } catch let error as AutomationError { throw ValidationError(error.message) }
        }
    }

    struct Remove: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Remove a job with its runs and their logs.")
        @Argument(help: "The name of the job.") var job: String
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .remove(job) }
    }

    struct Enable: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Turn a job on.")
        @Argument(help: "The name of the job.") var job: String
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .enable(job, true) }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.list(reply) }
    }

    struct Disable: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Turn a job off; it stays in the list.")
        @Argument(help: "The name of the job.") var job: String
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .enable(job, false) }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.list(reply) }
    }

    struct Run: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Run a job now, also while the schedules are paused.")
        @Argument(help: "The name of the job.") var job: String
        @Flag(name: .long, help: "Take the next run of the schedule now; it does not run again at its time.") var early = false
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .run(job, early: early) }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.runs(reply) }
    }

    struct Cancel: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Stop a run with everything it started.")
        @Argument(help: "The run, for example sync.12, or the job.") var run: String
        @Flag(name: .long, help: "Kill it at once.") var force = false
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .cancel(run, force: force) }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.runs(reply) }
    }

    struct Runs: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "List the runs, the newest first.")
        @Argument(help: "Only the runs of this job.") var job: String?
        @Option(name: .long, help: "How many.") var limit = AutomationCommand.defaultRuns
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .runs(job: job, limit: limit) }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.runs(reply) }
    }

    struct Log: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Print the end of a run's output.")
        @Argument(help: "The run, for example sync.12, or the job for its newest one.") var run: String
        @Option(name: .long, help: "How many bytes, at most 1048576.") var limit = AutomationCommand.defaultLog
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .log(run, limit: limit) }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.log(reply) }
    }

    struct Session: AutomationRequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Open the terminal of a running job in the app; after the run the conversation of its agent, or a shell in the job's folder.")
        @Argument(help: "The run, for example sync.12, or the job for its newest one.") var run: String
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .session(run: run) }
    }

    struct Preview: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Say what a schedule means and when it runs next.")
        @Argument(help: "The schedule, for example '30 8 * * mon-fri'.") var schedule: String
        @Option(name: .long, help: "How many times to print.") var count = 5
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .preview(schedule, count: count) }
        func text(_ reply: AutomationReply) -> String { AutomationFormatter.preview(reply) }
    }

    struct Status: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Print how many jobs run and what runs next.")
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .status }
        func text(_ reply: AutomationReply) -> String { reply.status.map { AutomationFormatter.status($0) } ?? "" }
    }

    struct Pause: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Stop starting jobs on their schedules. What runs goes on.")
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .set(paused: true, maxConcurrent: nil, logBudget: nil) }
        func text(_ reply: AutomationReply) -> String { reply.status.map { AutomationText.summary($0) } ?? "" }
    }

    struct Resume: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Start jobs on their schedules again. Times in the pause are not caught up.")
        @OptionGroup var options: BasicOptions
        func command() -> AutomationCommand { .set(paused: false, maxConcurrent: nil, logBudget: nil) }
        func text(_ reply: AutomationReply) -> String { reply.status.map { AutomationText.summary($0) } ?? "" }
    }

    struct Set: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "Change how many jobs run at once and how much room the logs get.")
        @Option(name: .long, help: "1 to 16 jobs. Monitors do not count.") var maxConcurrent: Int?
        @Option(name: .long, help: "Megabytes for all logs; the oldest runs go first.") var logBudget: Int?
        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard maxConcurrent != nil || logBudget != nil else { throw ValidationError("give --max-concurrent or --log-budget") }
        }

        func command() -> AutomationCommand { .set(paused: nil, maxConcurrent: maxConcurrent, logBudget: logBudget) }
        func text(_ reply: AutomationReply) -> String { reply.status.map { AutomationFormatter.status($0) } ?? "" }
    }

    struct Message: AutomationRequestCommand {
        static let configuration = CommandConfiguration(abstract: "From inside a run: post a message in the common chat. At most 3 for one run.")
        @Argument(help: "The text.") var words: [String]
        @Option(name: .long, help: "The run (default: $\(AutomationPlace.runVariable)).") var run: String?
        @OptionGroup var options: BasicOptions
        func command() throws -> AutomationCommand { .message(run: try currentRun(run), text: words.joined(separator: " ")) }
    }

    struct Report: AutomationRequestCommand {
        enum Outcome: String, ExpressibleByArgument { case success, error }
        static let configuration = CommandConfiguration(abstract: "From inside a run: say whether the work succeeded, whatever the exit code is.")
        @Argument(help: "success or error.") var outcome: Outcome
        @Argument(help: "One line about it.") var note: [String] = []
        @Option(name: .long, help: "The run (default: $\(AutomationPlace.runVariable)).") var run: String?
        @OptionGroup var options: BasicOptions

        func command() throws -> AutomationCommand {
            .report(run: try currentRun(run), .init(failed: outcome == .error, note: note.joined(separator: " ")))
        }
    }

    struct Secret: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Keys and tokens for jobs, kept in the login keychain.",
            discussion: "Nothing prints a value, and a log shows it as <secret NAME>. A job reads a secret only after the user allowed it in the app.",
            subcommands: [List.self, Set.self, Remove.self])

        struct List: AutomationRequestCommand {
            static let configuration = CommandConfiguration(abstract: "List the secrets without their values.")
            @OptionGroup var options: BasicOptions
            func command() -> AutomationCommand { .secrets }
            func text(_ reply: AutomationReply) -> String { AutomationFormatter.secrets(reply.secrets ?? []) }
        }

        struct Set: AutomationRequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Save a secret. The value is asked for, or read from the standard input.",
                discussion: "There is no option for the value: an argument stays in the history of the shell.")
            @Argument(help: "The name, for example github-token.") var name: String
            @Option(name: .long, help: "What it is for.") var description: String?
            @Flag(name: .long, help: "Change the description only.") var keepValue = false
            @OptionGroup var options: BasicOptions

            func validate() throws {
                guard !keepValue || description != nil else { throw ValidationError("--keep-value requires --description") }
            }

            func command() throws -> AutomationCommand { .setSecret(name, value: keepValue ? nil : try Self.value(name), description: description) }

            private static func value(_ name: String) throws -> String {
                if isatty(STDIN_FILENO) != 0 {
                    guard let typed = getpass("Value of \(name): "), strlen(typed) > 0 else { throw ValidationError("the value is empty") }
                    return String(cString: typed)
                }
                let text = try decodeTypedStdin(FileHandle.standardInput.readDataToEndOfFile())
                // `echo` and an editor end the value with a newline
                return text.hasSuffix("\n") ? String(text.dropLast()) : text
            }
        }

        struct Remove: AutomationRequestCommand {
            static let configuration = CommandConfiguration(abstract: "Remove a secret and its value.")
            @Argument(help: "The name of the secret.") var name: String
            @OptionGroup var options: BasicOptions
            func command() -> AutomationCommand { .removeSecret(name) }
        }
    }
}

/// The run a command was started in.
func currentRun(_ given: String?, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String {
    guard let run = given ?? environment[AutomationPlace.runVariable], !run.isEmpty else {
        throw ValidationError("this works only inside a run; name one with --run")
    }
    return run
}

enum AutomationFormatter {
    static func list(_ reply: AutomationReply, now: Date = Date(), in zone: TimeZone = .current) -> String {
        let jobs = (reply.jobs ?? []).map { node in
            let folder = node.job.folder.map { "[\($0)]" }
            return [node.id, folder, node.words, AutomationText.next(node, now: now, in: zone), AutomationText.last(node, now: now, in: zone)]
                .compactMap { $0 }.joined(separator: "  ")
        }
        return (jobs.isEmpty ? ["no automations"] : jobs + (reply.status?.paused == true ? ["(paused)"] : [])).joined(separator: "\n")
    }

    static func saved(_ reply: AutomationReply, now: Date = Date(), in zone: TimeZone = .current) -> String {
        guard let node = reply.jobs?.first else { return "ok" }
        var lines = ["\(node.id): \(node.words)" + (node.next.map { ", next \(AutomationText.when($0, now: now, in: zone))" } ?? "")]
        lines += (reply.missingSecrets ?? []).map { "the secret \($0) has no value yet, run: \(AutomationText.setCommand($0))" }
        if node.waitsForPermission { lines.append("it may not read its secrets yet: the user has to click Allow, in the chat or in Automations") }
        return lines.joined(separator: "\n")
    }

    static func runs(_ reply: AutomationReply, now: Date = Date(), in zone: TimeZone = .current) -> String {
        let runs = (reply.runs ?? []).map { AutomationText.line($0, now: now, in: zone) }
        return runs.isEmpty ? "no runs" : runs.joined(separator: "\n")
    }

    static func log(_ reply: AutomationReply) -> String {
        let text = reply.log ?? ""
        let cut = reply.truncated == true ? "(only the end; all of it: \(reply.runs?.first?.log ?? "?"))\n" : ""
        return cut + (text.hasSuffix("\n") ? String(text.dropLast()) : text)
    }

    static func preview(_ reply: AutomationReply, in zone: TimeZone = .current) -> String {
        let times = (reply.times ?? []).map { AutomationText.stamp(Date(timeIntervalSince1970: $0), in: zone) }
        return ([reply.words ?? ""] + (times.isEmpty ? ["no fixed times"] : times)).joined(separator: "\n")
    }

    static func status(_ status: AutomationStatus, now: Date = Date(), in zone: TimeZone = .current) -> String {
        let megabytes = (Double(status.logBytes) / 1_048_576 * 10).rounded() / 10
        return [AutomationText.summary(status, now: now, in: zone), status.queued > 0 ? "\(status.queued) waiting" : nil,
                "at most \(AutomationText.count(status.maxConcurrent, "job")) at once", "logs: \(megabytes) of \(status.logBudget) MB",
                "folder: \(status.folder)"].compactMap { $0 }.joined(separator: "\n")
    }

    static func secrets(_ secrets: [AutomationSecretNode]) -> String {
        guard !secrets.isEmpty else { return "no secrets" }
        return secrets.map { secret in
            [secret.name, secret.description, secret.usedBy.isEmpty ? "not used" : "used by \(secret.usedBy.joined(separator: ", "))",
             secret.problem.map { "(\($0))" }].compactMap { $0 }.joined(separator: "  ")
        }.joined(separator: "\n")
    }
}
#endif
