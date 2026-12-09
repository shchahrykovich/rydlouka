import agtermCore
import NIOConcurrencyHelpers

/// What the connections read: the routes and the open ports. The server replaces it when a route changes.
final class RouterState: Sendable {
    struct Snapshot: Sendable {
        var table = RouteTable()
        var ports = RouterPorts(http: nil, https: nil)
    }

    private let box = NIOLockedValueBox(Snapshot())

    var snapshot: Snapshot { box.withLockedValue { $0 } }

    func update(_ change: (inout Snapshot) -> Void) {
        box.withLockedValue { change(&$0) }
    }
}
