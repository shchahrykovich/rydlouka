import agtermCore

extension SocketClient {
    /// One route per line for `router list`; a changed route prints its address alone, for a script to take.
    static func formatRoutes(_ routes: [ControlRouteNode], status: ControlRouterStatus?, isList: Bool) -> String {
        let problems = status?.problems ?? []
        guard isList else { return (routes.map(\.address) + problems).joined(separator: "\n") }
        guard !routes.isEmpty else { return (["no routes"] + problems).joined(separator: "\n") }
        return (routes.map { route in
            let state = route.online ? "online" : "offline"
            let note = route.note.map { "  # \($0)" } ?? ""
            // the status lines below already name a busy port
            let problem = route.problem.flatMap { problems.contains($0) ? nil : "  (\($0))" } ?? ""
            return "\(route.address) → \(route.target)  \(state)\(problem)\(note)"
        } + problems).joined(separator: "\n")
    }

    static func formatRouterStatus(_ status: ControlRouterStatus) -> String {
        let ports = [status.http.map { "http \($0)" }, status.https.map { "https \($0)" }].compactMap { $0 }
        let certificate = switch status.certificate {
        case .none: "certificate: not made yet"
        case .trusted: "certificate: trusted"
        case .notTrusted: "certificate: not trusted, run: \(ForkBranding.cliName) router trust"
        case .broken: "certificate: cannot be used"
        }
        return (["ports: \(ports.isEmpty ? "closed" : ports.joined(separator: ", "))",
                 "routes: \(status.online) of \(status.routes) online", certificate]
            + [status.certificateFile.map { "certificate file: \($0)" }].compactMap { $0 }
            + status.problems.map { "problem: \($0)" }).joined(separator: "\n")
    }
}
