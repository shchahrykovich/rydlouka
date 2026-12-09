import Foundation

/// What one session spent on one tool.
public struct ToolUse: Codable, Equatable, Sendable {
    public struct Call: Codable, Equatable, Sendable {
        public var text: String
        public var at: Date
        public var costMicros: Int
        public var isError: Bool
    }

    public var session: String
    public var project: String
    public var tool: String
    public var calls: Int
    public var errors: Int
    public var costMicros: Int
    /// The costliest calls, the most cost first.
    public var top: [Call]

    private static let topCalls = 10

    /// The tool uses of these sessions; a session that cannot be read is left out.
    public static func read(_ sessions: [UsageSession]) -> [ToolUse] {
        let found = Collected<[ToolUse]>()
        DispatchQueue.concurrentPerform(iterations: sessions.count) { i in
            if let uses = try? of(sessions[i]) { found.append(uses) }
        }
        return found.values.flatMap(\.self)
    }

    private static func of(_ session: UsageSession) throws -> [ToolUse] {
        var lanes = try SessionReader.lanes(of: session.transcript)
        return SpendAnalysis.causes(&lanes).filter { $0.kind == .tool }.map { cause in
            let top = cause.items.sorted { $0.costMicros > $1.costMicros }.prefix(topCalls).map { item in
                let event = lanes[item.lane].events[item.event]
                return Call(text: event.text ?? cause.name, at: event.start, costMicros: item.costMicros, isError: event.isError)
            }
            return ToolUse(session: session.id, project: session.project, tool: cause.name, calls: cause.count, errors: cause.errors,
                           costMicros: cause.costMicros, top: top)
        }
    }
}

/// One of Claude Code's own tools, or one MCP server with all of its tools, over many sessions.
public struct ToolRow: Codable, Equatable, Sendable, Identifiable {
    public struct Project: Codable, Equatable, Sendable {
        public var name: String
        public var costMicros: Int
    }

    public struct Call: Codable, Equatable, Sendable {
        public var session: String
        public var tool: String
        public var call: ToolUse.Call
    }

    public var name: String
    public var isServer: Bool
    public var calls = 0
    public var errors = 0
    public var sessions = 0
    public var costMicros = 0
    public var projects: [Project] = []
    public var top: [Call] = []

    public var id: String { (isServer ? "server " : "tool ") + name }

    private static let topCalls = 10

    /// `mcp__wiki__get_page` as `wiki` and `get_page`.
    public static func server(of tool: String) -> (server: String, tool: String)? {
        guard tool.hasPrefix("mcp__") else { return nil }
        let rest = tool.dropFirst("mcp__".count)
        guard let split = rest.range(of: "__"), split.lowerBound > rest.startIndex, split.upperBound < rest.endIndex else { return nil }
        return (String(rest[..<split.lowerBound]), String(rest[split.upperBound...]))
    }

    /// The most cost first.
    public static func rows(_ uses: [ToolUse]) -> [ToolRow] {
        Dictionary(grouping: uses) { server(of: $0.tool)?.server ?? " " + $0.tool }.map { key, uses in
            let isServer = !key.hasPrefix(" ")
            var row = ToolRow(name: isServer ? key : String(key.dropFirst()), isServer: isServer)
            for use in uses {
                row.calls += use.calls
                row.errors += use.errors
                row.costMicros += use.costMicros
            }
            row.sessions = Set(uses.map(\.session)).count
            row.projects = Dictionary(grouping: uses, by: \.project).map { Project(name: $0.key, costMicros: $0.value.reduce(0) { $0 + $1.costMicros }) }
                .sorted { ($1.costMicros, $0.name) < ($0.costMicros, $1.name) }
            let calls = uses.flatMap { use in use.top.map { Call(session: use.session, tool: server(of: use.tool)?.tool ?? use.tool, call: $0) } }
            row.top = Array(calls.sorted { $0.call.costMicros > $1.call.costMicros }.prefix(topCalls))
            return row
        }.sorted { ($1.costMicros, $0.name) < ($0.costMicros, $1.name) }
    }
}
