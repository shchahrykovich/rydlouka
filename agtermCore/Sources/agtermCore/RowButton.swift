import Foundation

/// The kind of sidebar row a button sits on.
public enum RowButtonPlace: String, Codable, Sendable {
    case workspace, folder
}

/// The buttons the sidebar has by itself. The raw value is the button's id.
public enum RowButtonBuiltin: String, CaseIterable, Sendable {
    case channel, folder, open, claude, terminal

    /// A folder holds neither channels nor folders.
    public func fits(_ place: RowButtonPlace) -> Bool {
        place == .workspace || (self != .channel && self != .folder)
    }

    public var title: String {
        switch self {
        case .channel: "New Channel"
        case .folder: "Add Folder"
        case .open: "Open folder"
        case .claude: "New Claude Session"
        case .terminal: "New Session"
        }
    }
}

/// A button a workspace or folder row shows on hover: a built-in one, or the user's own with one action.
public struct RowButton: Codable, Sendable, Equatable, Identifiable {
    public enum Action: Equatable, Sendable {
        case builtin(RowButtonBuiltin)
        /// Opens a session in the row's directory that runs the shell line.
        case session(String)
        /// Runs the shell line in the background, in the row's directory.
        case run(String)
        /// Opens the row's directory in an app: a name, a bundle id or the path of an `.app`.
        case app(String)
    }

    public let id: String
    public internal(set) var action: Action
    public internal(set) var label: String?
    /// The icon in place of the button's own: an SF Symbol, or the name of an image in `IconStore`. At most one is set.
    public internal(set) var symbol: String?
    public internal(set) var image: String?

    public static let maxCount = 10

    public init(_ builtin: RowButtonBuiltin) {
        id = builtin.rawValue
        action = .builtin(builtin)
    }

    init(id: String, action: Action) {
        self.id = id
        self.action = action
    }

    public static func defaults(for place: RowButtonPlace) -> [RowButton] {
        RowButtonBuiltin.allCases.filter { $0.fits(place) }.map(RowButton.init)
    }

    public var builtin: RowButtonBuiltin? {
        if case .builtin(let builtin) = action { builtin } else { nil }
    }

    /// What the button is called: its label, else what it does.
    public var title: String {
        if let label { return label }
        switch action {
        case .builtin(let builtin): return builtin.title
        case .session(let line), .run(let line): return line
        case .app(let app): return "Open in \(((app as NSString).lastPathComponent as NSString).deletingPathExtension)"
        }
    }

    static func isValidID(_ id: String) -> Bool {
        (1...32).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    enum CodingKeys: String, CodingKey {
        case id, session, run, app, label, symbol, image
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        let own: [Action] = [try c.decodeIfPresent(String.self, forKey: .session).map(Action.session),
                             try c.decodeIfPresent(String.self, forKey: .run).map(Action.run),
                             try c.decodeIfPresent(String.self, forKey: .app).map(Action.app)].compactMap(\.self)
        if let builtin = RowButtonBuiltin(rawValue: id) {
            action = .builtin(builtin)
        } else {
            guard Self.isValidID(id), own.count == 1 else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "no such button: \(id)")
            }
            action = own[0]
        }
        label = try c.decodeIfPresent(String.self, forKey: .label)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        image = try c.decodeIfPresent(String.self, forKey: .image).flatMap { IconStore.isValidName($0) ? $0 : nil }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        switch action {
        case .builtin: break
        case .session(let line): try c.encode(line, forKey: .session)
        case .run(let line): try c.encode(line, forKey: .run)
        case .app(let app): try c.encode(app, forKey: .app)
        }
        try c.encodeIfPresent(label, forKey: .label)
        try c.encodeIfPresent(symbol, forKey: .symbol)
        try c.encodeIfPresent(image, forKey: .image)
    }
}

extension KeyedDecodingContainer {
    private struct Readable: Decodable {
        let button: RowButton?
        init(from decoder: Decoder) { button = try? RowButton(from: decoder) }
    }

    /// Drops a button this build does not know instead of failing the row that holds it.
    func rowButtons(forKey key: Key) -> [RowButton]? {
        ((try? decodeIfPresent([Readable].self, forKey: key)) ?? nil)?.compactMap(\.button)
    }
}

/// Where a button goes. `index` counts from 1.
public enum RowButtonPosition: Equatable, Sendable {
    case first, last, left, right
    case index(Int)

    public init?(_ text: String) {
        switch text {
        case "first": self = .first
        case "last": self = .last
        case "left": self = .left
        case "right": self = .right
        default:
            guard let index = Int(text), index > 0 else { return nil }
            self = .index(index)
        }
    }

    /// The index to insert at in a list of `count` buttons; `current` is where the button was before it was taken out.
    func destination(from current: Int, count: Int) -> Int {
        let index = switch self {
        case .first: 0
        case .last: count
        case .left: current - 1
        case .right: current + 1
        case .index(let index): index - 1
        }
        return max(0, min(index, count))
    }
}

/// What an add or a set says about a button; nil keeps what it has.
public struct RowButtonEdit: Equatable, Sendable {
    public enum Icon: Equatable, Sendable {
        case symbol(String)
        case image(String)
        case standard
    }

    public var action: RowButton.Action?
    public var label: String?
    public var icon: Icon?

    public init(action: RowButton.Action? = nil, label: String? = nil, icon: Icon? = nil) {
        self.action = action
        self.label = label
        self.icon = icon
    }

    func applied(to button: RowButton) -> RowButton {
        var button = button
        if let action { button.action = action }
        if let label { button.label = label }
        switch icon {
        case .symbol(let name): (button.symbol, button.image) = (name, nil)
        case .image(let name): (button.symbol, button.image) = (nil, name)
        case .standard: (button.symbol, button.image) = (nil, nil)
        case nil: break
        }
        return button
    }
}

public struct RowButtonRefusal: Error, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

public enum RowButtonChange: Equatable, Sendable {
    case add(String, RowButtonEdit, at: RowButtonPosition)
    case set(String, RowButtonEdit)
    case move(String, RowButtonPosition)
    case remove(String)
    case reset

    /// The row's own set after the change; nil when it is the default one.
    public func applied(to own: [RowButton]?, on place: RowButtonPlace) -> Result<[RowButton]?, RowButtonRefusal> {
        let defaults = RowButton.defaults(for: place)
        var buttons = own ?? defaults
        func index(of id: String) -> Result<Int, RowButtonRefusal> {
            buttons.firstIndex { $0.id == id }.map(Result.success) ?? .failure(RowButtonRefusal("the row has no button \(id)"))
        }
        switch self {
        case .reset:
            return .success(nil)
        case .add(let id, let edit, let position):
            guard !buttons.contains(where: { $0.id == id }) else { return .failure(RowButtonRefusal("the row already has a button \(id)")) }
            guard buttons.count < RowButton.maxCount else {
                return .failure(RowButtonRefusal("a row has at most \(RowButton.maxCount) buttons"))
            }
            switch Self.button(id, edit, on: place) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let button): buttons.insert(button, at: position.destination(from: buttons.count, count: buttons.count))
            }
        case .set(let id, let edit):
            switch index(of: id) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let index):
                guard edit.action == nil || buttons[index].builtin == nil else { return .failure(Self.fixedAction(id)) }
                buttons[index] = edit.applied(to: buttons[index])
            }
        case .move(let id, let position):
            switch index(of: id) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let index):
                let button = buttons.remove(at: index)
                buttons.insert(button, at: position.destination(from: index, count: buttons.count))
            }
        case .remove(let id):
            switch index(of: id) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let index): buttons.remove(at: index)
            }
        }
        return .success(buttons == defaults ? nil : buttons)
    }

    private static func fixedAction(_ id: String) -> RowButtonRefusal {
        RowButtonRefusal("\(id) is a built-in button, its action cannot change; add a button with another name")
    }

    private static func button(_ id: String, _ edit: RowButtonEdit, on place: RowButtonPlace) -> Result<RowButton, RowButtonRefusal> {
        if let builtin = RowButtonBuiltin(rawValue: id) {
            guard edit.action == nil else { return .failure(fixedAction(id)) }
            guard builtin.fits(place) else { return .failure(RowButtonRefusal("the button \(id) works only on a workspace")) }
            return .success(edit.applied(to: RowButton(builtin)))
        }
        guard RowButton.isValidID(id) else {
            return .failure(RowButtonRefusal("invalid button name \(id): use 1 to 32 letters, digits, - or _"))
        }
        guard let action = edit.action else {
            let names = RowButton.defaults(for: place).map(\.id).joined(separator: "|")
            return .failure(RowButtonRefusal("no built-in button \(id) (\(names)); a button of your own needs session, run or app"))
        }
        return .success(edit.applied(to: RowButton(id: id, action: action)))
    }
}

public enum RowButtonLine {
    /// The terminal command that runs `line` in `directory` with the PATH of the user's own shell. The folder is set
    /// after the shell's start files, which can end with `cd`.
    public static func terminalCommand(_ line: String, in directory: String, shell: String) -> String {
        let quoted = CommandRestore.shellQuotedLine
        let script = "cd " + quoted([directory]) + " || exit\n" + line
        return quoted([shell] + (shell.hasSuffix("/zsh") ? ["+m"] : []) + ["-lic", "exec " + quoted(["/bin/sh", "-c", script])])
    }
}
