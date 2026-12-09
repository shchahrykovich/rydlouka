import agtermCore
import Foundation
import RouterServer

/// What the app adds to the router: its ports and what the sidebar shows of it.
extension Router {
    /// A Debug build leaves 80 and 443 to the installed app. `AGTERM_ROUTER_HTTP_PORT` and
    /// `AGTERM_ROUTER_HTTPS_PORT` name other ports.
    static func ports(environment: [String: String]) -> RouterPorts {
        #if DEBUG
        let standard = RouterPorts(http: 10_080, https: 10_443)
        #else
        let standard = RouterPorts(http: 80, https: 443)
        #endif
        func port(_ name: String) -> Int? { environment[name].flatMap(Int.init).flatMap { (1...65_535).contains($0) ? $0 : nil } }
        return RouterPorts(http: port("AGTERM_ROUTER_HTTP_PORT") ?? standard.http, https: port("AGTERM_ROUTER_HTTPS_PORT") ?? standard.https)
    }

    /// The routes of each session that added some, by session id.
    private var routesBySession: [UUID: [LocalRoute]] {
        Dictionary(grouping: table.routes.filter { $0.session.flatMap(UUID.init(uuidString:)) != nil }) { UUID(uuidString: $0.session ?? "")! }
    }

    /// The names the sidebar shows under a session, `site.localhost/api`.
    var sessionNames: [UUID: [String]] {
        routesBySession.mapValues { $0.map { route in
            route.kind == .tcp ? address(route) : route.fullName + (route.path ?? "")
        } }
    }

    /// The addresses `tree` reports on a session, by its id.
    var sessionAddresses: [String: [String]] {
        Dictionary(uniqueKeysWithValues: routesBySession.map { ($0.key.uuidString, $0.value.map(address)) })
    }
}

extension Router.Notice {
    /// The tooltip of the mark in the sidebar.
    var summary: String {
        switch self {
        case let .portsInUse(ports): RouterText.inUse(ports)
        case .certificateNotTrusted: "Action needed: trust the certificate"
        }
    }
}
