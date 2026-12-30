import agtermCore
import Darwin
import Foundation
import Observation

/// The router of one app: its routes, their file, the open ports and which routes answer.
/// The ports are open only while there are routes, and a port another program has is tried again until it is free.
@MainActor
@Observable
public final class Router {
    public struct Configuration: Sendable {
        /// Holds `routes.json` and the certificate folder.
        public var directory: URL
        public var ports: RouterPorts
        /// Time between two looks at the ports, the certificate and the targets.
        public var interval: Duration
        /// The same while the Router view is on screen.
        public var watchedInterval: Duration
        /// Asks macOS to trust a certificate file, and returns with the user's answer.
        public var trust: @Sendable (URL) throws -> Void

        public init(directory: URL, ports: RouterPorts, interval: Duration = .seconds(10), watchedInterval: Duration = .seconds(3),
                    trust: @escaping @Sendable (URL) throws -> Void = { try CertificateTrust.add($0) }) {
            self.directory = directory
            self.ports = ports
            self.interval = interval
            self.watchedInterval = watchedInterval
            self.trust = trust
        }
    }

    public enum Event: Equatable, Sendable {
        case added(LocalRoute)
        /// `exited` is true when the route went away with its process.
        case removed(LocalRoute, exited: Bool)
        case online(LocalRoute)
        case offline(LocalRoute)
        /// The program that opened the route's session ended; the route itself stays.
        case openerExited(LocalRoute)
    }

    public private(set) var table = RouteTable()
    /// The keys of the routes that answered at the last look; nil before the first look at a route.
    public private(set) var answers: [String: Bool] = [:]
    public private(set) var openPorts = RouterPorts(http: nil, https: nil)
    /// The shared ports another program has.
    public private(set) var portsInUse: [Int] = []
    /// Why the shared ports could not be opened, when no other program has them.
    public private(set) var portProblem: String?
    /// The TCP routes whose own port another program has, by key.
    public private(set) var tcpPortsInUse: [String: Int] = [:]
    public private(set) var certificate = ControlRouterStatus.Certificate.none
    public private(set) var certificateProblem: String?
    /// True while macOS shows its password dialog for the certificate.
    public private(set) var isAskingForTrust = false
    /// Why `routes.json` could not be read; the file is kept beside the new one.
    public private(set) var fileProblem: String?

    @ObservationIgnored public var onEvent: ((Event) -> Void)?
    /// How many Router views are on screen.
    @ObservationIgnored public var watchers = 0 {
        didSet { if watchers > 0, oldValue == 0 { look() } }
    }

    private let configuration: Configuration
    @ObservationIgnored private let server = RouterServer()
    @ObservationIgnored private var certificates: RouterCertificates?
    @ObservationIgnored private var owners: [Int32: any DispatchSourceProcess] = [:]
    @ObservationIgnored private var openers: [Int32: any DispatchSourceProcess] = [:]
    @ObservationIgnored private var lastChange: Task<Void, Never>?
    @ObservationIgnored private var loop: Task<Void, Never>?

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    // MARK: start and stop

    /// Brings back the saved routes and opens their ports.
    public func start() async {
        await change {
            self.table = self.load()
            self.server.update(self.table)
            for pid in Set(self.table.routes.compactMap(\.ownerPID)) { self.watch(owner: pid) }
            for pid in Set(self.table.routes.compactMap(\.openerPID)) { self.watch(opener: pid) }
            for route in self.table.routes where route.kind == .tcp { await self.openTCP(route) }
            await self.openShared()
        }
        look()
    }

    public func stop() async {
        loop?.cancel()
        loop = nil
        for source in [owners, openers].flatMap(\.values) { source.cancel() }
        (owners, openers) = ([:], [:])
        await change {
            await self.server.close()
            for route in self.table.routes where route.kind == .tcp { await self.server.closeTCP(host: route.host) }
            self.openPorts = RouterPorts(http: nil, https: nil)
        }
    }

    /// Changes run one after another, so two commands never work on the same port at once.
    private func change<T: Sendable>(_ body: @escaping @MainActor () async -> T) async -> T {
        let previous = lastChange
        let task = Task {
            await previous?.value
            return await body()
        }
        lastChange = Task { _ = await task.value }
        return await task.value
    }

    private func tryChange<T: Sendable>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        try await change { () async -> Result<T, any Error> in
            do { return .success(try await body()) } catch { return .failure(error) }
        }.get()
    }

    // MARK: routes

    /// Adds a route, or replaces the one with the same name and path. Returns it in its one form.
    @discardableResult
    public func add(_ given: LocalRoute) async throws -> LocalRoute {
        let route = try await tryChange { try await self.insert(given) }
        onEvent?(.added(route))
        await refresh()
        look()
        return route
    }

    private func insert(_ given: LocalRoute) async throws -> LocalRoute {
        var route = try table.validated(given, ports: configuration.ports)
        if let pid = route.ownerPID, kill(pid, 0) != 0, errno == ESRCH {
            throw RouterFailure("process \(pid) does not run, so the route would go away at once")
        }
        let replaced = table[route.key]
        // the same server on another port
        if route.openerPID == nil, route.ownerPID != nil, replaced?.ownerPID == route.ownerPID { route.openerPID = replaced?.openerPID }
        if route.kind == .tcp {
            if route.listenPort == 0, let old = replaced, old.kind == .tcp { route.listenPort = old.listenPort }
            do {
                route.listenPort = try await server.openTCP(route)
            } catch let error as RouterServer.PortsInUse {
                if let old = replaced, old.kind == .tcp { await openTCP(old) }
                throw RouterFailure(RouterText.inUse(error.ports))
            }
            tcpPortsInUse[route.key] = nil
        } else if replaced?.kind == .tcp {
            await server.closeTCP(host: route.host)
        }
        table.insert(route)
        server.update(table)
        answers[route.key] = nil
        if let replaced { forgetProcesses(of: replaced) }
        if let pid = route.ownerPID { watch(owner: pid) }
        if let pid = route.openerPID { watch(opener: pid) }
        if route.kind == .http, openPorts.http == nil { await openShared() }
        try save()
        return route
    }

    /// Removes the route with this key, `shop` or `shop/blog`.
    @discardableResult
    public func remove(_ key: String) async throws -> LocalRoute {
        let key = LocalRoute.key(from: key)
        let route = try await tryChange {
            guard let route = self.table[key] else { throw RouterFailure("there is no route \"\(key)\"") }
            await self.drop([route])
            try self.save()
            return route
        }
        onEvent?(.removed(route, exited: false))
        return route
    }

    private func drop(_ routes: [LocalRoute]) async {
        for route in routes {
            table.remove(route.key)
            answers[route.key] = nil
            tcpPortsInUse[route.key] = nil
            forgetProcesses(of: route)
        }
        server.update(table)
        for route in routes where route.kind == .tcp { await server.closeTCP(host: route.host) }
        guard !hasHTTPRoutes else { return }
        await server.close()
        openPorts = server.ports
        portsInUse = []
        portProblem = nil
    }

    // MARK: routes of a process

    private func watch(owner pid: Int32) {
        guard owners[pid] == nil else { return }
        owners[pid] = watch(pid) { $0.ownerExited(pid) }
    }

    private func watch(opener pid: Int32) {
        guard openers[pid] == nil else { return }
        openers[pid] = watch(pid) { $0.openerExited(pid) }
    }

    private func watch(_ pid: Int32, exited: @escaping @MainActor (Router) -> Void) -> any DispatchSourceProcess {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { @Sendable [weak self] in
            MainActor.assumeIsolated { if let self { exited(self) } }
        }
        source.activate()
        // it may have ended before the source was active
        if kill(pid, 0) != 0, errno == ESRCH { Task { exited(self) } }
        return source
    }

    private func forgetProcesses(of route: LocalRoute) {
        if let pid = route.ownerPID, !table.routes.contains(where: { $0.ownerPID == pid }) { owners.removeValue(forKey: pid)?.cancel() }
        if let pid = route.openerPID, !table.routes.contains(where: { $0.openerPID == pid }) { openers.removeValue(forKey: pid)?.cancel() }
    }

    private func openerExited(_ pid: Int32) {
        Task {
            let left = await change {
                let left = self.table.routes.filter { $0.openerPID == pid }
                for var route in left {
                    route.openerPID = nil
                    self.table.insert(route)
                }
                self.openers.removeValue(forKey: pid)?.cancel()
                if !left.isEmpty { try? self.save() }
                return left
            }
            for route in left { onEvent?(.openerExited(route)) }
        }
    }

    private func ownerExited(_ pid: Int32) {
        Task {
            let gone = await change {
                let gone = self.table.routes.filter { $0.ownerPID == pid }
                guard !gone.isEmpty else { return gone }
                await self.drop(gone)
                // a route left in the file is dropped at the next start, its process being gone
                try? self.save()
                return gone
            }
            for route in gone { onEvent?(.removed(route, exited: true)) }
        }
    }

    // MARK: ports

    private var hasHTTPRoutes: Bool { table.routes.contains { $0.kind == .http } }

    private func openShared() async {
        guard hasHTTPRoutes else { return }
        if configuration.ports.https != nil { await loadCertificates() }
        do {
            portProblem = nil
            try await server.open(configuration.ports, certificates: certificates)
            portsInUse = []
        } catch let error as RouterServer.PortsInUse {
            portsInUse = error.ports
        } catch {
            portsInUse = []
            portProblem = "the ports could not be opened: \(error.localizedDescription)"
        }
        openPorts = server.ports
    }

    private func openTCP(_ route: LocalRoute) async {
        do {
            _ = try await server.openTCP(route)
            tcpPortsInUse[route.key] = nil
        } catch {
            tcpPortsInUse[route.key] = route.listenPort
        }
    }

    // MARK: the certificate

    private var certificateDirectory: URL { configuration.directory.appendingPathComponent("certificate") }

    private func loadCertificates() async {
        guard certificates == nil else { return }
        let directory = certificateDirectory
        do {
            certificates = try await Task.detached { try RouterCertificates(directory: directory) }.value
            certificateProblem = nil
            await checkTrust()
        } catch {
            certificate = .broken
            certificateProblem = (error as? RouterCertificates.Problem)?.message ?? "the router certificate cannot be made: \(error.localizedDescription)"
        }
    }

    private func checkTrust() async {
        guard let certificates else { return }
        let trusted = await Task.detached { certificates.isTrusted() }.value
        let now: ControlRouterStatus.Certificate = trusted ? .trusted : .notTrusted
        if certificate != now { certificate = now }
    }

    /// Asks macOS to trust the certificate; returns when the user has answered the password dialog.
    public func trustCertificate() async throws {
        guard !isAskingForTrust else { throw RouterFailure("macOS already asks for the password") }
        isAskingForTrust = true
        defer { isAskingForTrust = false }
        await change { await self.loadCertificates() }
        guard let certificates else { throw RouterFailure(certificateProblem ?? "there is no certificate") }
        await checkTrust()
        guard certificate != .trusted else { return }
        let trust = configuration.trust
        do {
            try await Task.detached { try trust(certificates.certificateFile) }.value
        } catch {
            let reason = (error as? CertificateTrust.Refused)?.reason ?? error.localizedDescription
            throw RouterFailure("macOS did not trust the certificate: \(reason.isEmpty ? "the request was cancelled" : reason)")
        }
        await checkTrust()
        guard certificate == .trusted else { throw RouterFailure("macOS took the certificate but still does not trust it") }
    }

    // MARK: what answers

    /// Starts the repeated look, or makes it look now.
    private func look() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.table.isEmpty || self.watchers > 0 else { return }
                await self.refresh()
                try? await Task.sleep(for: self.watchers > 0 ? self.configuration.watchedInterval : self.configuration.interval)
            }
        }
    }

    /// Looks at every target, opens the ports that became free and checks the certificate.
    public func refresh() async {
        if !portsInUse.isEmpty || !tcpPortsInUse.isEmpty {
            await change {
                if !self.portsInUse.isEmpty { await self.openShared() }
                for key in self.tcpPortsInUse.keys { if let route = self.table[key] { await self.openTCP(route) } }
            }
        }
        if certificate == .notTrusted { await checkTrust() }
        let routes = table.routes
        let server = server
        let found = await withTaskGroup(of: (LocalRoute, Bool).self) { group in
            for route in routes { group.addTask { (route, await server.answers(route)) } }
            var found: [(LocalRoute, Bool)] = []
            for await answer in group { found.append(answer) }
            return found
        }
        for (route, isOnline) in found where table[route.key] == route && answers[route.key] != isOnline {
            let before = answers[route.key]
            answers[route.key] = isOnline
            // the first look at a new route is no change, only its state
            if before != nil { onEvent?(isOnline ? .online(route) : .offline(route)) }
        }
    }

    // MARK: the file

    private var file: URL { configuration.directory.appendingPathComponent("routes.json") }

    private struct SavedRoute: Codable {
        let route: LocalRoute
        /// When the owner started, which tells it from a later process with the same number.
        let ownerStarted: UInt64?
        let openerStarted: UInt64?
    }

    /// The start of a running process in microseconds.
    private static func startTime(of pid: Int32?) -> UInt64? {
        guard let pid else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private func load() -> RouteTable {
        guard let data = try? Data(contentsOf: file) else { return RouteTable() }
        do {
            let saved = try JSONDecoder().decode([SavedRoute].self, from: data)
            return RouteTable(saved.filter {
                guard let pid = $0.route.ownerPID else { return true }
                return $0.ownerStarted != nil && $0.ownerStarted == Self.startTime(of: pid)
            }.map {
                var route = $0.route
                if $0.openerStarted == nil || $0.openerStarted != Self.startTime(of: route.openerPID) { route.openerPID = nil }
                return route
            })
        } catch {
            let kept = configuration.directory.appendingPathComponent("routes.unreadable.json")
            try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.moveItem(at: file, to: kept)
            fileProblem = "the saved routes could not be read; the file is now \(kept.path)"
            return RouteTable()
        }
    }

    private func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: configuration.directory, withIntermediateDirectories: true)
            let saved = table.routes.map {
                SavedRoute(route: $0, ownerStarted: Self.startTime(of: $0.ownerPID), openerStarted: Self.startTime(of: $0.openerPID))
            }
            try encoder.encode(saved).write(to: file, options: .atomic)
        } catch {
            throw RouterFailure("the routes work, but they could not be saved: \(error.localizedDescription)")
        }
    }
}

/// A refused command, with the text the agent reads.
public struct RouterFailure: Error, Equatable {
    public let message: String

    init(_ message: String) {
        self.message = message
    }
}

// MARK: - what the app and the commands show

extension Router {
    /// The ports for an address a browser opens with no warning: HTTPS only once the certificate is trusted.
    private var addressPorts: RouterPorts {
        let ports = openPorts.http == nil ? configuration.ports : openPorts
        return RouterPorts(http: ports.http, https: certificate == .trusted ? ports.https : nil)
    }

    public func address(_ route: LocalRoute) -> String {
        route.address(ports: addressPorts)
    }

    /// Why the route does not work, or nil.
    public func problem(_ route: LocalRoute) -> String? {
        if let port = tcpPortsInUse[route.key] { return RouterText.inUse([port]) }
        if route.kind == .http, !portsInUse.isEmpty { return RouterText.inUse(portsInUse) }
        if route.kind == .http, let portProblem { return portProblem }
        return answers[route.key] == false ? "Not answering: \(RouterText.notAnswering(route))" : nil
    }

    /// True when the address leads to a target that answers.
    public func isOnline(_ route: LocalRoute) -> Bool { answers[route.key] == true && problem(route) == nil }

    public func node(_ route: LocalRoute) -> ControlRouteNode {
        ControlRouteNode(route: route, address: address(route), online: isOnline(route), problem: problem(route))
    }

    /// What needs the user, for the mark in the sidebar and the notice on the page.
    public enum Notice: Equatable, Sendable {
        case portsInUse([Int])
        case certificateNotTrusted
    }

    public var notice: Notice? {
        if !portsInUse.isEmpty { return .portsInUse(portsInUse) }
        return hasHTTPRoutes && certificate == .notTrusted ? .certificateNotTrusted : nil
    }

    public var status: ControlRouterStatus {
        let tcp = tcpPortsInUse.values.sorted().map { RouterText.inUse([$0]) }
        let shared = portsInUse.isEmpty ? [] : [RouterText.inUse(portsInUse)]
        return ControlRouterStatus(
            http: openPorts.http, https: openPorts.https, routes: table.routes.count, online: table.routes.count(where: isOnline),
            certificate: certificate, certificateFile: certificates?.certificateFile.path,
            problems: shared + tcp + [portProblem, certificateProblem, fileProblem].compactMap { $0 })
    }
}
