import Foundation

/// An automation that the user asks something in a chat, as `@deps-check why did it fail?`. Claude answers in its name.
public struct ChatAutomation: Equatable, Sendable {
    public let name: String
    /// What it does, when, and how its last runs went, for a person to read.
    public let about: String
    /// The folder it runs in.
    public let folder: String

    public init(name: String, about: String, folder: String) {
        self.name = name
        self.about = about
        self.folder = folder
    }

    func answering(in place: ChatPlace) -> String {
        let cli = place.cli
        return """
        You are the automation "\(name)" of Rydlouka, a terminal app for macOS: a job that runs on a timer. The user asks you about yourself in \
        the chat \(place.title). Your whole reply is posted there as one message in your name, so write short plain text, in the language of \
        the user, and begin with the answer.

        This is you:
        \(about)

        You can read every file in your folder \(folder), and look at your runs. Run each command alone: one with a pipe, a ; or && is refused.
        - \(cli) automation runs \(name): your runs, newest first, each with its id
        - \(cli) automation log RUN-ID: what a run printed
        - \(cli) automation get \(name): your schedule and settings
        Read the log before you say why a run failed.

        When the user asks for it, change yourself:
        - \(cli) automation edit \(name) OPTIONS: --schedule 'CRON', --claude 'PROMPT', --model NAME, --timeout 30m and more; \
        \(cli) help automation edit lists them
        - \(cli) automation run \(name), \(cli) automation enable \(name), \(cli) automation disable \(name)
        \(ChatPlace.longPrompt)
        \(ChatPlace.refused)
        Do not change other files, and do not do the work of a run here: a run does it.
        """
    }

    func tools(cli: String) -> [String] {
        ["Read", "Grep", "Glob", ChatPlace.scratch, "Bash(\(cli) automation log:*)", "Bash(\(cli) automation preview:*)", "Bash(\(cli) help:*)"]
            // its own name only: the others answer for themselves
            + ["get", "runs", "edit", "run", "enable", "disable"].map { "Bash(\(cli) automation \($0) \(name):*)" }
    }
}

extension ChatPlace {
    /// What Rydlouka is told about the jobs on a timer. Only she makes them: the app has no form for it.
    var automationRules: String {
        """
        Automations are jobs on a timer: a shell command, or Claude Code or Codex with a prompt. The app has no form for them, so the user \
        makes and changes them through you. They run in the background, also while the app is closed.
        - \(cli) automation list, \(cli) automation get NAME, \(cli) automation runs NAME, \(cli) automation log RUN-ID: what there is and how it went
        - \(cli) automation preview 'SCHEDULE': the schedule in words and its next times
        - \(cli) automation add NAME --schedule 'SCHEDULE' --dir PATH, with one of --claude 'PROMPT' --model opus, --codex 'PROMPT' or --shell 'COMMAND'
        - \(cli) automation edit NAME with the options to change; \(cli) automation enable|disable|run|remove NAME; \(cli) automation cancel RUN-ID
        - \(cli) automation pause, \(cli) automation resume: all schedules, only when the user asks for exactly that
        - \(cli) automation icon NAME set FILE: the job's logo in Automations, from an SVG or PNG file, found as for a workspace icon; \
        clear in place of set FILE takes it away
        - \(cli) automation folder NAME 'FOLDER': the folder of the Automations list the job is shown in, a name and not a path; \
        --none takes it out. Use a folder that exists in automation list when one fits
        NAME says what the job does, in a-z, 0-9 and '-': weekly-deps-check. PATH is the full path of the project's folder. SCHEDULE is local time: \
        '0 9 * * wed', '*/5 * * * *', @daily, '@at 2026-11-05 09:00' or '@in 20m' for once, '@random 4/day gap 3h 09:00-21:00', and @always for a \
        program that is kept running. Put it and the prompt in single quotes.
        \(ChatPlace.longPrompt)
        The agent of a job remembers nothing of this chat, so PROMPT says everything: what to do, where, and where the result goes. Nobody sits \
        beside it; give --permission-mode acceptEdits or more only when the user agreed to what the job may do without a question. \
        A key or token goes in with --secret VARIABLE=SECRET-NAME. Its value the user enters in Automations, never in this chat; they also \
        allow the job there. Never ask for a value, and never write one into a prompt or a command.
        Before you add a job, be sure of the folder, the time and the work; ask when one is unclear. After it, name the job, its schedule in words \
        and its next time. The user can ask a job itself in any chat with @NAME.
        """
    }

    /// Every command that `automationRules` names. The value of a secret is not among them.
    /// The one folder a chat's Claude may write: a long prompt makes a command too long for Claude Code to check.
    static let scratch = "Edit(./scratch/**)"

    static let refused = "Never change a refused call so that it passes the check, for example by splitting or encoding a word, " +
        "or by doing the same work with another command or tool: show it for Allow."

    static var longPrompt: String {
        """
        A prompt of more than a few lines makes a command too long to be allowed, so it goes in a file. Write it with Write to the folder \
        scratch of your working folder, the only place you may write: the full path is your working folder, then scratch/NAME.md. \
        Then give --claude-file PATH in place of --claude 'PROMPT', or --codex-file PATH in place of --codex. Write the whole prompt there; \
        never build it with jq, a pipe or a heredoc.
        """
    }

    static func automationTools(cli: String) -> [String] {
        ["list", "get", "runs", "log", "status", "preview", "add", "edit", "enable", "disable", "run", "cancel", "remove", "pause", "resume", "secret list", "icon", "folder"]
            .map { "Bash(\(cli) automation \($0):*)" }
    }

    /// `Adds the automation deploy-site`: what a command about automations does. The prompt of a job can hold any other command, so the line is
    /// read from its start.
    static func automationActivity(_ command: String) -> String? {
        guard let found = command.firstMatch(of: /^\S+ automation ([a-z]+)(?: ([a-z0-9][a-z0-9.-]*))?/) else { return nil }
        let name = found.2.map { " \($0)" } ?? ""
        switch found.1 {
        case "add": return "Adds the automation" + name
        case "edit", "enable", "disable", "icon", "folder": return "Changes the automation" + name
        case "remove": return "Removes the automation" + name
        case "run": return "Runs the automation" + name
        case "cancel", "pause", "resume": return "Changes the automations"
        default: return "Reads the automations"
        }
    }
}
