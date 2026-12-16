import Foundation

/// What `workspace.buttons` and `folder.buttons` take besides the target and the `mode`.
public struct RowButtonArgs: Codable, Equatable, Sendable {
    public var button: String?
    /// The action of a button of the user's own: exactly one of the three.
    public var session: String?
    public var run: String?
    public var app: String?
    public var label: String?
    public var symbol: String?
    /// iconData is a base64 SVG or PNG.
    public var iconData: String?
    public var standardIcon: Bool?
    /// first, last, left, right, or a number from 1.
    public var position: String?

    public init(button: String? = nil) { self.button = button }
}

/// The buttons of one row, the reply of `workspace.buttons` and `folder.buttons`.
public struct ControlRowButtons: Codable, Equatable, Sendable {
    /// place and id name the row that shows the buttons: a folder that shares the row of its workspace answers with the workspace.
    public var place: RowButtonPlace
    public var id: String
    public var name: String
    /// custom is false while the row shows the default set.
    public var custom: Bool
    public var buttons: [RowButton]
    /// The built-in buttons of the set that do not show now: turned off in Settings, or with no folder to open.
    public var hidden: [String]?

    public init(place: RowButtonPlace, id: String, name: String, own: [RowButton]?, hidden: [String]) {
        self.place = place
        self.id = id
        self.name = name
        custom = own != nil
        buttons = own ?? RowButton.defaults(for: place)
        self.hidden = hidden.isEmpty ? nil : hidden
    }
}

public enum RowButtonCommand: Equatable, Sendable {
    case list
    case change(RowButtonChange)
    /// Does what a click on a button of the user's own does.
    case press(String)
}

extension ControlDispatcher {
    func dispatchRowButtons(_ request: ControlRequest) async -> ControlResponse {
        let place: RowButtonPlace = request.cmd == .folderButtons ? .folder : .workspace
        let target = request.target?.trimmedOrNil
        guard place == .workspace || target != nil else {
            return ControlResponse(ok: false, error: "folder.buttons requires a folder name or id")
        }
        switch rowButtonCommand(request.args) {
        case .failure(let refusal): return ControlResponse(ok: false, error: "\(request.cmd.rawValue): \(refusal.message)")
        case .success(let command): return await actions.perform(command, on: place, target: target, in: Self.scope(request.args))
        }
    }

    private func rowButtonCommand(_ args: ControlArgs?) -> Result<RowButtonCommand, RowButtonRefusal> {
        let given = args?.rowButton ?? RowButtonArgs()
        switch args?.mode {
        case nil, "list": return .success(.list)
        case "reset": return .success(.change(.reset))
        default: break
        }
        guard let id = given.button?.trimmedOrNil else { return .failure(RowButtonRefusal("\(args?.mode ?? "") requires a button")) }
        switch args?.mode {
        case "remove": return .success(.change(.remove(id)))
        case "press": return .success(.press(id))
        case "move":
            guard let position = given.position.flatMap(RowButtonPosition.init) else {
                return .failure(RowButtonRefusal("a position is first, last, left, right or a number from 1"))
            }
            return .success(.change(.move(id, position)))
        case "add":
            let position = given.position.map(RowButtonPosition.init) ?? .last
            guard let position, position != .left, position != .right else {
                return .failure(RowButtonRefusal("a new button goes first, last or to a number from 1"))
            }
            return rowButtonEdit(given).map { .change(.add(id, $0, at: position)) }
        case "set":
            return rowButtonEdit(given).flatMap {
                $0 == RowButtonEdit() ? .failure(RowButtonRefusal("set requires an action, a label or an icon")) : .success(.change(.set(id, $0)))
            }
        case let mode: return .failure(RowButtonRefusal("invalid mode \(mode ?? "") (list|add|set|move|remove|reset|press)"))
        }
    }

    private func rowButtonEdit(_ args: RowButtonArgs) -> Result<RowButtonEdit, RowButtonRefusal> {
        let actions = [args.session?.trimmedOrNil.map(RowButton.Action.session), args.run?.trimmedOrNil.map(RowButton.Action.run),
                       args.app?.trimmedOrNil.map(RowButton.Action.app)].compactMap(\.self)
        let icons = [args.symbol, args.iconData, args.standardIcon == true ? "" : nil].compactMap(\.self)
        guard [args.session, args.run, args.app].compactMap(\.self).count == actions.count else {
            return .failure(RowButtonRefusal("the action is empty"))
        }
        guard actions.count <= 1 else { return .failure(RowButtonRefusal("a button takes one of session, run and app")) }
        guard icons.count <= 1 else { return .failure(RowButtonRefusal("a button takes one of a symbol, an image and the standard icon")) }
        var edit = RowButtonEdit(action: actions.first, label: args.label.map(TerminalText.sanitized)?.trimmedOrNil)
        if let symbol = args.symbol?.trimmedOrNil { edit.icon = .symbol(symbol) }
        if args.standardIcon == true { edit.icon = .standard }
        guard let encoded = args.iconData else { return .success(edit) }
        guard let data = Data(base64Encoded: encoded), let store = self.actions.iconStore else {
            return .failure(RowButtonRefusal("the image cannot be read"))
        }
        return store.put(data).mapError { RowButtonRefusal($0.message) }.map {
            edit.icon = .image($0)
            return edit
        }
    }
}
