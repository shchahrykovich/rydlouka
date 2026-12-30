import Foundation

/// One route as `router.list`, `router.add` and `router.remove` report it.
public struct ControlRouteNode: Codable, Sendable, Equatable {
    /// key is the host plus the path, which `router.remove` takes.
    public var key: String
    /// address is what a user opens: `https://shop.localhost/blog`, or `db.shop.localhost:15432` for TCP.
    public var address: String
    public var kind: LocalRoute.Kind
    public var target: String
    /// project is the last label of the host, by which the Router view groups the routes.
    public var project: String
    public var online: Bool
    /// problem says why the route does not answer, or why its port is not open.
    public var problem: String?
    public var note: String?
    public var session: String?
    /// ownerPID is the process the route goes away with; a route without one stays until it is removed.
    public var ownerPID: Int32?
    /// openerPID is the program whose end closes the route's session, unless the user turned that off.
    public var openerPID: Int32?
    public var httpsOnly: Bool?
    public var stripPath: Bool?

    public init(route: LocalRoute, address: String, online: Bool, problem: String? = nil) {
        key = route.key
        self.address = address
        kind = route.kind
        target = route.target
        project = route.project
        self.online = online
        self.problem = problem
        note = route.note.isEmpty ? nil : route.note
        session = route.session
        ownerPID = route.ownerPID
        openerPID = route.openerPID
        httpsOnly = route.httpsOnly ? true : nil
        stripPath = route.stripPath ? true : nil
    }
}

/// What `router.status` reports.
public struct ControlRouterStatus: Codable, Sendable, Equatable {
    public enum Certificate: String, Codable, Sendable {
        /// The router has made none yet: it does so with the first HTTP route or on `router.trust`.
        case none
        case trusted
        case notTrusted = "not-trusted"
        /// HTTPS is off, for the reason in `problems`.
        case broken
    }

    /// http and https are the open ports, absent while a port is not open.
    public var http: Int?
    public var https: Int?
    public var routes: Int
    public var online: Int
    public var certificate: Certificate
    /// certificateFile is the PEM file of the router's authority, for a program with a trust list of its own.
    public var certificateFile: String?
    /// problems are what keeps the router from working, in words. Empty when nothing does.
    public var problems: [String]

    public init(http: Int?, https: Int?, routes: Int, online: Int, certificate: Certificate, certificateFile: String? = nil,
                problems: [String] = []) {
        self.http = http
        self.https = https
        self.routes = routes
        self.online = online
        self.certificate = certificate
        self.certificateFile = certificateFile
        self.problems = problems
    }
}

/// The sentences the app, the page and the command line share.
public enum RouterText {
    /// `Port 80 is in use`, `Ports 80 and 443 are in use`.
    public static func inUse(_ ports: [Int]) -> String {
        ports.count == 1 ? "Port \(ports[0]) is in use" : "Ports \(ports.map(String.init).joined(separator: " and ")) are in use"
    }

    /// Why a route that does not answer is off line.
    public static func notAnswering(_ route: LocalRoute) -> String {
        if let folder = route.folder { return "the folder \(folder) is not there" }
        guard let port = try? RouteTarget(route.target).port else { return "the target is not valid" }
        return "nothing listens on port \(port)"
    }
}
