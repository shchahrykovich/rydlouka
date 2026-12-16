import Foundation

/// What `resource.*` takes besides the target, the workspace and the folder.
public struct ResourceArgs: Codable, Equatable, Sendable {
    /// page, app or automation.
    public var kind: String?
    public var url: String?
    public var command: String?
    public var directory: String?
    public var job: String?
    /// The folder of the workspace the row goes under.
    public var folder: String?
    /// click, launch or always.
    public var start: String?
    /// The minutes without use after which it stops; 0 is never.
    public var stopAfter: Int?
    /// An SF Symbol; empty goes back to the usual one.
    public var symbol: String?
    /// Whether `resource.add` opens it at once.
    public var open: Bool?

    public init() {}
}

/// A page, a terminal app or an automation of a workspace, in the replies of `resource.*` and in `tree`.
public struct ControlResourceNode: Codable, Equatable, Sendable {
    public var kind: String
    /// The id, name and place are omitted in `tree`, where the node sits on its row.
    public var id: String?
    public var name: String?
    public var workspace: String?
    public var workspaceName: String?
    public var window: String?
    public var start: String?
    /// The minutes without use after which it stops; omitted for never.
    public var stopAfter: Int?
    /// waiting, idle, user or ended; omitted while it runs.
    public var stopped: String?
    public var command: String?
    public var directory: String?
    public var url: String?
    public var symbol: String?
    public var job: String?

    @MainActor
    public init?(_ session: Session) {
        guard let resource = session.resource else { return nil }
        let rule = resource.rule
        kind = session.content == .page ? "page" : "app"
        start = rule.start.rawValue
        stopAfter = rule.start == .always ? nil : rule.idleMinutes
        stopped = resource.stopped?.rawValue
        command = rule.command
        directory = rule.directory
        url = session.pageURL?.absoluteString
        symbol = rule.symbol
    }

    public init(_ automation: WorkspaceAutomation) {
        kind = "automation"
        id = automation.id.uuidString
        job = automation.job
    }
}

/// What a change of a resource names; nil leaves a part as it is.
public struct ResourceEdit: Equatable, Sendable {
    public var name: String?
    public var start: ResourceStart?
    public var stopAfter: Int?
    public var command: String?
    public var directory: String?
    public var url: URL?
    public var symbol: String?

    public init() {}

    public func applied(to rule: ResourceRule) -> ResourceRule {
        var rule = rule
        if let start { rule.start = start }
        if let stopAfter { rule.idleMinutes = stopAfter == 0 ? nil : stopAfter }
        if let command { rule.command = command }
        if let directory { rule.directory = directory }
        if let symbol { rule.symbol = symbol.isEmpty ? nil : symbol }
        return rule
    }
}

public enum ResourceCommand: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case page(URL), app(String), automation(String) }

    case list
    case add(Kind, ResourceEdit, folder: String?, open: Bool)
    case set(String, ResourceEdit)
    case show(String)
    case start(String)
    case stop(String)
    case remove(String)
}

extension ControlDispatcher {
    func dispatchResource(_ request: ControlRequest) async -> ControlResponse {
        switch Self.resourceCommand(request) {
        case .failure(let refusal): ControlResponse(ok: false, error: "\(request.cmd.rawValue): \(refusal.message)")
        case .success(let command): await actions.perform(command, in: Self.scope(request.args))
        }
    }

    static func resourceCommand(_ request: ControlRequest) -> Result<ResourceCommand, ResourceRefusal> {
        let args = request.args?.resource ?? ResourceArgs()
        if request.cmd == .resourceList { return .success(.list) }
        if request.cmd == .resourceAdd {
            return resourceEdit(args, name: request.args?.name).flatMap { edit in
                resourceKind(args, edit).map { .add($0, edit, folder: args.folder?.trimmedOrNil, open: args.open == true) }
            }
        }
        let target = request.target?.trimmedOrNil ?? "active"
        switch request.cmd {
        case .resourceShow: return .success(.show(target))
        case .resourceStart: return .success(.start(target))
        case .resourceStop: return .success(.stop(target))
        case .resourceRemove:
            return request.target?.trimmedOrNil.map { .success(.remove($0)) } ?? .failure(ResourceRefusal("a target is required"))
        default: return resourceEdit(args, name: request.args?.name).map { .set(target, $0) }
        }
    }

    private static func resourceKind(_ args: ResourceArgs, _ edit: ResourceEdit) -> Result<ResourceCommand.Kind, ResourceRefusal> {
        switch args.kind {
        case "page": edit.url.map { .success(.page($0)) } ?? .failure(ResourceRefusal("a page needs a url"))
        case "app": edit.command.map { .success(.app($0)) } ?? .failure(ResourceRefusal("a terminal app needs a command"))
        case "automation": args.job?.trimmedOrNil.map { .success(.automation($0)) } ?? .failure(ResourceRefusal("the name of a job is required"))
        default: .failure(ResourceRefusal("invalid kind \(args.kind ?? "") (page|app|automation)"))
        }
    }

    private static func resourceEdit(_ args: ResourceArgs, name: String?) -> Result<ResourceEdit, ResourceRefusal> {
        var edit = ResourceEdit()
        edit.name = name.map(TerminalText.sanitized)?.trimmedOrNil
        if let start = args.start {
            guard let value = ResourceStart(rawValue: start) else {
                return .failure(ResourceRefusal("invalid start \(start) (\(ResourceStart.allCases.map(\.rawValue).joined(separator: "|")))"))
            }
            edit.start = value
        }
        if let minutes = args.stopAfter {
            guard 0 ... 10080 ~= minutes else { return .failure(ResourceRefusal("the time without use is 0 to 10080 minutes; 0 is never")) }
            edit.stopAfter = minutes
        }
        if let text = args.url {
            guard let url = ResourceAddress.url(text) else { return .failure(ResourceRefusal("not a web address: \(text)")) }
            edit.url = url
        }
        if let command = args.command {
            guard let line = command.trimmedOrNil else { return .failure(ResourceRefusal("the command is empty")) }
            edit.command = line
        }
        edit.directory = args.directory?.trimmedOrNil
        edit.symbol = args.symbol
        return .success(edit)
    }
}
