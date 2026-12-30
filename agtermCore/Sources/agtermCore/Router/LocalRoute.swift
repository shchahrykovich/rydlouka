import Foundation

/// A refused route, with the text the agent reads: it says what to write instead.
public struct LocalRouteError: Error, Equatable, Sendable {
    public let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// A name under `.localhost` and where it leads. Its identity is the host plus the path.
/// A route with `ownerPID` lives as long as that process; any other lives until it is removed.
public struct LocalRoute: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Served on the shared HTTP and HTTPS ports, chosen by name.
        case http
        /// Served on its own loopback port, chosen by that port.
        case tcp
    }

    public static let domain = "localhost"
    /// `router.localhost` lists the routes, so no route can take the name.
    public static let listHost = "router"
    public static let maxNoteLength = 500
    static let maxPathLength = 200
    static let maxHostLength = 253 - domain.count - 1

    /// host is the name without `.localhost`, for example `feat-login.shop`.
    public var host: String
    /// path is the prefix an HTTP route answers: `/blog` answers `/blog` and `/blog/...`. Nil answers the rest.
    public var path: String?
    public var kind: Kind
    /// target is `http://`, `https://` or `tcp://` plus a loopback host and port, or `file://` plus a folder.
    public var target: String
    /// listenPort is the port clients of a TCP route connect to; 0 asks for a free one.
    public var listenPort: Int?
    public var httpsOnly: Bool
    /// stripPath removes `path` before the request reaches the target.
    public var stripPath: Bool
    public var note: String
    public var ownerPID: Int32?
    /// openerPID is the program that opened the session of a dev server; the app closes the session when it ends.
    public var openerPID: Int32?
    /// session is the id of the session that added the route.
    public var session: String?

    public init(host: String, path: String? = nil, kind: Kind = .http, target: String, listenPort: Int? = nil,
                httpsOnly: Bool = false, stripPath: Bool = false, note: String = "", ownerPID: Int32? = nil,
                session: String? = nil) {
        self.host = host
        self.path = path
        self.kind = kind
        self.target = target
        self.listenPort = listenPort
        self.httpsOnly = httpsOnly
        self.stripPath = stripPath
        self.note = note
        self.ownerPID = ownerPID
        self.session = session
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        host = try values.decode(String.self, forKey: .host)
        path = try values.decodeIfPresent(String.self, forKey: .path)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .http
        target = try values.decode(String.self, forKey: .target)
        listenPort = try values.decodeIfPresent(Int.self, forKey: .listenPort)
        httpsOnly = try values.decodeIfPresent(Bool.self, forKey: .httpsOnly) ?? false
        stripPath = try values.decodeIfPresent(Bool.self, forKey: .stripPath) ?? false
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        ownerPID = try values.decodeIfPresent(Int32.self, forKey: .ownerPID)
        openerPID = try values.decodeIfPresent(Int32.self, forKey: .openerPID)
        session = try values.decodeIfPresent(String.self, forKey: .session)
    }

    /// The host plus the path, `shop` or `shop/blog`: how a command names a route.
    public var key: String { host + (path ?? "") }

    /// The last label of the host: `api.shop` belongs to the project `shop`.
    public var project: String { host.split(separator: ".").last.map(String.init) ?? host }

    public var fullName: String { "\(host).\(Self.domain)" }

    /// The folder a folder route serves; nil for a route to a server.
    public var folder: String? {
        target.hasPrefix(RouteTarget.folderScheme) ? String(target.dropFirst(RouteTarget.folderScheme.count)) : nil
    }

    /// What a user opens or connects to. `ports` are the ones the router really listens on.
    public func address(ports: RouterPorts) -> String {
        guard kind == .http else { return "\(fullName):\(listenPort ?? 0)" }
        if let https = ports.https { return "https://\(fullName)\(https == 443 ? "" : ":\(https)")\(path ?? "")" }
        let http = ports.http ?? 80
        return "http://\(fullName)\(http == 80 ? "" : ":\(http)")\(path ?? "")"
    }
}

/// The shared ports the router listens on; nil for one it could not open.
public struct RouterPorts: Codable, Equatable, Sendable {
    public var http: Int?
    public var https: Int?

    public init(http: Int?, https: Int?) {
        self.http = http
        self.https = https
    }
}

/// A parsed route target that has a port.
public struct RouteTarget: Equatable, Sendable {
    public enum Scheme: String, Sendable { case http, https, tcp }

    public static let folderScheme = "file://"

    public let scheme: Scheme
    /// `127.0.0.1`, `localhost` or `::1`, as written.
    public let host: String
    public let port: Int

    public init(_ text: String) throws {
        let bad = LocalRouteError("target \"\(text)\" is not valid: give a port, a folder, or http://, https:// or tcp:// "
            + "plus 127.0.0.1, localhost or [::1] and a port")
        guard let separator = text.range(of: "://"), let scheme = Scheme(rawValue: String(text[..<separator.lowerBound])) else { throw bad }
        var rest = text[separator.upperBound...]
        if rest.hasSuffix("/") { rest = rest.dropLast() }
        let host: Substring, port: Substring
        if rest.hasPrefix("[") {
            guard let close = rest.range(of: "]:") else { throw bad }
            host = rest[rest.index(after: rest.startIndex)..<close.lowerBound]
            port = rest[close.upperBound...]
        } else {
            guard let colon = rest.lastIndex(of: ":") else { throw bad }
            host = rest[..<colon]
            port = rest[rest.index(after: colon)...]
        }
        guard port.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(port), (1...65_535).contains(number) else { throw bad }
        guard ["127.0.0.1", "localhost", "::1"].contains(host.lowercased()) else {
            throw LocalRouteError("target \"\(text)\" is not on this Mac: only 127.0.0.1, localhost and [::1] are allowed")
        }
        self.scheme = scheme
        self.host = host.lowercased()
        self.port = number
    }

    /// The addresses to try in order. A dev server told `localhost` may listen on only one of the two families.
    public var addresses: [String] {
        host == "localhost" ? ["127.0.0.1", "::1"] : [host]
    }

    /// `8000` becomes a target on this Mac; any other text stays as it is.
    public static func expand(_ text: String, kind: LocalRoute.Kind) -> String {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return text }
        return "\(kind == .tcp ? "tcp" : "http")://localhost:\(text)"
    }
}
