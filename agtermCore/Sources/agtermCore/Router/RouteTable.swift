import Foundation

/// The routes, their rules and the lookup by name and path.
public struct RouteTable: Equatable, Sendable {
    private var byKey: [String: LocalRoute] = [:]

    public init(_ routes: [LocalRoute] = []) {
        for route in routes { byKey[route.key] = route }
    }

    /// By project, then by host, with a project's own name before `api.shop`, then by path.
    public var routes: [LocalRoute] {
        byKey.values.sorted { left, right in
            if left.project != right.project { return left.project < right.project }
            if left.host != right.host {
                return left.host == left.project || (right.host != right.project && left.host < right.host)
            }
            return (left.path ?? "") < (right.path ?? "")
        }
    }

    public var isEmpty: Bool { byKey.isEmpty }

    public subscript(key: String) -> LocalRoute? { byKey[key] }

    public mutating func insert(_ route: LocalRoute) {
        byKey[route.key] = route
    }

    @discardableResult
    public mutating func remove(_ key: String) -> LocalRoute? {
        byKey.removeValue(forKey: key)
    }

    /// Checks a route and writes it in its one form. `ports` are the router's own, which a TCP route cannot take.
    /// A route with the same key is left out of the checks, because the new one replaces it.
    public func validated(_ given: LocalRoute, ports: RouterPorts) throws -> LocalRoute {
        var route = given
        route.host = try LocalRoute.normalizedHost(given.host)
        route.path = try given.path.flatMap { try LocalRoute.normalizedPath($0) }
        route.note = given.note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard route.note.count <= LocalRoute.maxNoteLength else {
            throw LocalRouteError("the note is longer than \(LocalRoute.maxNoteLength) characters")
        }
        if given.target.hasPrefix(RouteTarget.folderScheme) || given.target.hasPrefix("/") {
            guard given.kind == .http else { throw LocalRouteError("a folder is only for HTTP routes") }
            route.target = try LocalRoute.normalizedFolder(given.target)
        } else {
            route.target = RouteTarget.expand(given.target, kind: given.kind)
            let scheme = try RouteTarget(route.target).scheme
            guard (scheme == .tcp) == (given.kind == .tcp) else {
                throw LocalRouteError(given.kind == .tcp ? "a TCP route needs a tcp:// target" : "an HTTP route needs an http:// or https:// target")
            }
        }
        switch route.kind {
        case .http: try checkHTTP(route)
        case .tcp: try checkTCP(&route, ports: ports)
        }
        return route
    }

    private func checkHTTP(_ route: LocalRoute) throws {
        guard route.listenPort == nil else { throw LocalRouteError("a listen port is only for TCP routes") }
        guard !route.stripPath || route.path != nil else { throw LocalRouteError("removing the path needs a path") }
        if route.path != nil, routes(of: route.host).contains(where: { $0.kind == .tcp }) {
            throw LocalRouteError("\"\(route.host)\" has a TCP route; a path needs a name without one")
        }
    }

    private func checkTCP(_ route: inout LocalRoute, ports: RouterPorts) throws {
        guard !route.httpsOnly else { throw LocalRouteError("HTTPS only is for HTTP routes") }
        guard route.path == nil, !route.stripPath else { throw LocalRouteError("a path is only for HTTP routes") }
        guard !routes(of: route.host).contains(where: { $0.path != nil }) else {
            throw LocalRouteError("\"\(route.host)\" has path routes; remove them before you add a TCP route")
        }
        let port = route.listenPort ?? 0
        route.listenPort = port
        guard port != 0 else { return }
        guard (1_024...65_535).contains(port) else { throw LocalRouteError("listen port \(port) is not valid; use 1024 to 65535") }
        guard port != ports.http, port != ports.https else { throw LocalRouteError("listen port \(port) is the router's own port") }
        guard try port != RouteTarget(route.target).port else {
            throw LocalRouteError("listen port \(port) is the target port; the route would connect to itself")
        }
        if let other = byKey.values.first(where: { $0.listenPort == port && $0.host != route.host }) {
            throw LocalRouteError("listen port \(port) is already used by \"\(other.host)\"")
        }
    }

    private func routes(of host: String) -> [LocalRoute] {
        byKey.values.filter { $0.host == host }
    }

    /// The HTTP route for a `Host` header and a request path. The nearest name with a matching route wins, then its
    /// longest path: `feat-x.shop` answers with `shop` while it has no route of its own.
    public func lookup(host name: String, path: String) -> LocalRoute? {
        for host in Self.candidates(name) {
            let best = routes(of: host)
                .filter { $0.kind == .http && Self.matches($0.path, path) }
                .max { ($0.path?.utf8.count ?? 0) < ($1.path?.utf8.count ?? 0) }
            if let best { return best }
        }
        return nil
    }

    /// Whether some HTTP route answers this name, whatever the path: only such a name gets a certificate.
    public func serves(_ name: String) -> Bool {
        Self.candidates(name).contains { host in routes(of: host).contains { $0.kind == .http } }
    }

    static func matches(_ routePath: String?, _ requestPath: String) -> Bool {
        guard let routePath else { return true }
        return requestPath == routePath || requestPath.hasPrefix(routePath + "/")
    }

    /// `a.b.shop` gives itself, `b.shop` and `shop`.
    private static func candidates(_ name: String) -> [String] {
        guard let key = hostKey(name) else { return [] }
        let labels = key.split(separator: ".", omittingEmptySubsequences: false)
        return labels.indices.map { labels[$0...].joined(separator: ".") }
    }

    /// `Feat.Shop.localhost:443` gives `feat.shop`; nil when the name is not under `.localhost`.
    public static func hostKey(_ name: String) -> String? {
        var name = name.lowercased()
        if let colon = name.lastIndex(of: ":"), name[name.index(after: colon)...].allSatisfy({ $0.isASCII && $0.isNumber }) {
            name = String(name[..<colon])
        }
        while name.hasSuffix(".") { name.removeLast() }
        guard name.hasSuffix(".\(LocalRoute.domain)") else { return nil }
        let key = name.dropLast(LocalRoute.domain.count + 1)
        return key.isEmpty ? nil : String(key)
    }
}
