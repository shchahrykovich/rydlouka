import Foundation

/// When a web page or a terminal app of a workspace starts.
public enum ResourceStart: String, Codable, Sendable, CaseIterable {
    /// When the user opens its row.
    case click
    /// With the app.
    case launch
    /// With the app, and again each time its program ends; it never stops for being unused.
    case always
}

/// How a web page or a terminal app of a workspace starts and stops (`resource.add`, `resource.set`).
public struct ResourceRule: Codable, Equatable, Sendable {
    public static let defaultIdleMinutes = 15
    public static let idleChoices = [5, 15, 30, 60, 120, 480]

    public var start: ResourceStart
    /// The minutes without use after which it stops; nil never stops it.
    public var idleMinutes: Int?
    /// The shell line of a terminal app and the folder it runs in; nil for a page.
    public var command: String?
    public var directory: String?
    /// The user's login shell, whose start files give the command its PATH.
    public var shell: String?
    /// The SF Symbol of the row, under an image set with `session.icon`.
    public var symbol: String?

    public init(start: ResourceStart = .click, idleMinutes: Int? = defaultIdleMinutes, command: String? = nil, directory: String? = nil,
                shell: String? = nil, symbol: String? = nil) {
        self.start = start
        self.idleMinutes = idleMinutes
        self.command = command
        self.directory = directory
        self.shell = shell
        self.symbol = symbol
    }

    /// `always` leaves no time to be unused.
    public var idleLimit: TimeInterval? { start == .always ? nil : idleMinutes.map { TimeInterval($0 * 60) } }

    /// The symbol a row shows without one of the user's own.
    public func symbolName(isPage: Bool) -> String {
        symbol ?? (isPage ? "globe" : command?.split(separator: " ").first == "ssh" ? "server.rack" : "terminal")
    }

    /// What the terminal runs. A program that fails leaves its output on the screen, and one that always runs is started again
    /// by the same script, so it goes on in a Live terminal while the app is closed. The script ends with its terminal,
    /// where `printf` fails.
    var terminalCommand: String? {
        guard let command else { return nil }
        let run = RowButtonLine.terminalCommand(command, in: directory ?? "/", shell: shell ?? "/bin/zsh")
        let script = start == .always ? """
        trap : INT
        pause=1
        while :; do
        begin=$(date +%s)
        \(run)
        code=$?
        [ $(($(date +%s) - begin)) -ge 60 ] && pause=1
        printf '\\n[Ended with code %s. Starts again in %s s, Control-C starts it now.]\\n' "$code" "$pause" || exit
        sleep "$pause"
        pause=$((pause * 2))
        [ "$pause" -gt 60 ] && pause=60
        done
        """ : """
        \(run)
        code=$?
        [ "$code" -eq 0 ] && exit
        printf '\\n[Ended with code %s. Press Return to close.]\\n' "$code" || exit
        read -r _
        exit "$code"
        """
        return CommandRestore.shellQuotedLine(["/bin/sh", "-c", script])
    }
}

/// Why a resource does not run.
public enum ResourceStop: String, Codable, Sendable {
    /// Not started yet since the app started.
    case waiting
    /// Unused for the time its rule gives.
    case idle
    case user
    /// Its program ended.
    case ended
}

/// Where a new page or terminal app is listed.
public struct ResourcePlace: Sendable {
    public let workspace: UUID
    public let folder: UUID?
    /// Shows it at once; otherwise it starts only if its rule says so.
    public let opens: Bool

    public init(workspace: UUID, folder: UUID? = nil, opens: Bool) {
        self.workspace = workspace
        self.folder = folder
        self.opens = opens
    }
}

/// The resource a session row is.
public struct SessionResource: Equatable, Sendable {
    public internal(set) var rule: ResourceRule
    /// nil while it runs.
    public internal(set) var stopped: ResourceStop?
    /// The page of a stopped row.
    var page: PageSnapshot?

    init(rule: ResourceRule, stopped: ResourceStop? = nil, page: PageSnapshot? = nil) {
        self.rule = rule
        self.stopped = stopped
        self.page = page
    }
}

extension Session {
    public var isStopped: Bool { resource?.stopped != nil }

    /// The address of a page row, also while it is stopped.
    public var pageURL: URL? { if case .url(let url) = pageSnapshot?.source { url } else { nil } }
}

extension Workspace {
    /// Whether anything runs in it: a stopped resource is as quiet as a folder.
    public var hasRunningSessions: Bool { sessions.contains { !$0.isStopped } }
}

/// A job shown in a workspace: its row tells when it runs next and how the last run ended.
public struct WorkspaceAutomation: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let job: String

    public init(id: UUID = UUID(), job: String) {
        self.id = id
        self.job = job
    }
}

public struct ResourceRefusal: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The address the user types for a web page.
public enum ResourceAddress {
    /// `stats.example.com` is https, and a name of this Mac, such as `localhost:3000`, is http.
    public static func url(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if text.contains("://") { return checked(text) }
        let host = text.prefix { $0 != "/" && $0 != ":" && $0 != "?" }.lowercased()
        let isLocal = host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || text.hasPrefix("[::1]")
        // a word alone is no site
        guard isLocal || host.contains(".") || text.dropFirst(host.count).hasPrefix(":") else { return nil }
        return checked((isLocal ? "http://" : "https://") + text)
    }

    private static func checked(_ text: String) -> URL? {
        guard let url = HtmlSource.webURL(text), url.host?.isEmpty == false else { return nil }
        return url
    }
}
