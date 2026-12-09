import Foundation

/// Reads the files of one session.
public enum SessionReader {
    public enum Failure: LocalizedError {
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case let .unreadable(path): return "Cannot read \(path)"
            }
        }
    }

    public static func detail(id: String, transcript: String) throws -> SessionDetail {
        var lanes = try lanes(of: transcript)
        for i in lanes.indices { ContextSplit.fill(&lanes[i]) }
        return build(id: id, lanes)
    }

    /// The main lane first, then every subagent whose file can be read.
    static func lanes(of transcript: String) throws -> [SessionDetail.Lane] {
        guard let main = read(transcript, .main()) else { throw Failure.unreadable(transcript) }
        let folder = subagentFolder(transcript)
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".jsonl") }
        return [main.finish()] + files.compactMap { file in
            let stem = file.dropLast(".jsonl".count)
            let id = String(stem.hasPrefix("agent-") ? stem.dropFirst("agent-".count) : stem)
            let path = folder + "/" + file
            return read(path, .subagent(id, LaneMeta.read(beside: path)))?.finish()
        }
    }

    /// The full texts of one lane; they are read only when a person looks at them.
    public static func texts(transcript: String, lane: String) throws -> [Int: EventText] {
        let isMain = lane == SessionDetail.Lane.main
        let path = isMain ? transcript : subagentFolder(transcript) + "/agent-\(lane).jsonl"
        let reader = isMain ? LaneReader.main(keepsTexts: true) : .subagent(lane, LaneMeta.read(beside: path), keepsTexts: true)
        guard let done = read(path, reader) else { throw Failure.unreadable(path) }
        return done.texts
    }

    private static func subagentFolder(_ transcript: String) -> String { String(transcript.dropLast(".jsonl".count)) + "/subagents" }

    private static func read(_ path: String, _ reader: LaneReader) -> LaneReader? {
        var reader = reader
        return LineReader.read(path) { reader.feed($0); return true } == nil ? nil : reader
    }

    static func build(id: String, _ read: [SessionDetail.Lane]) -> SessionDetail {
        var lanes = read
        lanes[1...].sort { ($0.startedAt ?? .distantPast, $0.id) < ($1.startedAt ?? .distantPast, $1.id) }
        link(&lanes)
        let causes = SpendAnalysis.causes(&lanes)
        let cost = lanes.reduce(0) { $0 + $1.costMicros }
        return SessionDetail(id: id, lanes: lanes, turns: turns(lanes), costMicros: cost, causes: causes,
                             tips: SpendTips.tips(lanes, causes, total: cost))
    }

    /// Links each subagent to the tool call that started it.
    private static func link(_ lanes: inout [SessionDetail.Lane]) {
        typealias Place = (lane: Int, event: Int)
        // one call can be in several lanes; the first one is the lane that made it
        var byCall: [String: [Place]] = [:]
        var byAgent: [String: [Place]] = [:]
        for (l, lane) in lanes.enumerated() {
            for (e, event) in lane.events.enumerated() where event.kind == .tool {
                if let call = event.toolUseID { byCall[call, default: []].append((l, e)) }
                if let agent = event.agentID { byAgent[agent, default: []].append((l, e)) }
            }
        }
        for l in lanes.indices.dropFirst() {
            let id = lanes[l].id
            func usable(_ places: [Place]?) -> Place? { places?.first { !descends(lanes, $0.lane, from: id) } }
            guard let place = usable(lanes[l].toolUseID.flatMap { byCall[$0] }) ?? usable(byAgent[id]) else { continue }
            lanes[l].parent = lanes[place.lane].id
            lanes[place.lane].events[place.event].agentID = id
        }
    }

    /// A lane below itself would be a loop.
    private static func descends(_ lanes: [SessionDetail.Lane], _ lane: Int, from id: String) -> Bool {
        var current: Int? = lane
        while let l = current {
            if lanes[l].id == id { return true }
            current = lanes[l].parent.flatMap { parent in lanes.firstIndex { $0.id == parent } }
        }
        return false
    }

    /// Each prompt of the main lane starts a turn. A subagent belongs to the turn in which its topmost lane started.
    private static func turns(_ lanes: [SessionDetail.Lane]) -> [SessionDetail.Turn] {
        var turns: [SessionDetail.Turn] = []
        for (e, event) in lanes[0].events.enumerated() {
            if event.kind == .prompt {
                turns.append(.init(event: e, prompt: event.text ?? "", start: event.start, end: event.end))
                continue
            }
            if turns.isEmpty { turns.append(.init(prompt: "(before the first prompt)", start: event.start, end: event.end)) }
            let last = turns.count - 1
            turns[last].end = max(turns[last].end, event.end)
            if event.kind == .answer { turns[last].costMicros += event.costMicros }
            if event.kind == .tool { turns[last].toolCalls += 1 }
        }
        guard !turns.isEmpty else { return [] }
        for lane in lanes.dropFirst() {
            var top = lane
            while let parent = top.parent, parent != SessionDetail.Lane.main, let next = lanes.first(where: { $0.id == parent }) { top = next }
            guard let start = top.startedAt else { continue }
            let turn = turns.lastIndex { $0.start <= start } ?? 0
            turns[turn].costMicros += lane.costMicros
            turns[turn].subagents.append(lane.id)
            if let end = lane.endedAt { turns[turn].end = max(turns[turn].end, end) }
        }
        return turns
    }
}

/// Puts the cost of each model call on what made it run. Every call reads the whole context again, so "Bash: 70%"
/// means: the calls that read Bash results cost 70% of the session.
enum SpendAnalysis {
    private struct Key: Hashable {
        var kind: SessionDetail.Cause.Kind
        var name: String
    }

    private struct Sum {
        var count = 0
        var errors = 0
        var calls = 0.0
        var cost = 0.0
        var errorCost = 0.0
        var context = 0.0
        var items: [SessionDetail.CallCost] = []
    }

    /// Also sets the `costMicros` of the prompts, tool calls and compactions.
    static func causes(_ lanes: inout [SessionDetail.Lane]) -> [SessionDetail.Cause] {
        var sums: [Key: Sum] = [:]
        for l in lanes.indices {
            // what came back since the last model call
            var since: [(key: Key, event: Int)] = []
            var paid: [Int: Double] = [:]
            for (e, event) in lanes[l].events.enumerated() {
                if let key = key(event, inMain: lanes[l].isMain) {
                    sums[key, default: Sum()].count += 1
                    if event.isError { sums[key]?.errors += 1 }
                    since.append((key, e))
                } else if event.kind == .answer, event.usage != nil {
                    if since.isEmpty {
                        let other = Key(kind: .other, name: "Other")
                        add(event, sharedBy: 1, failed: false, to: &sums[other, default: Sum()])
                        sums[other]?.items.append(.init(lane: l, event: e, costMicros: event.costMicros))
                    }
                    // results that came back together share the call
                    let count = Double(since.count)
                    for (key, cause) in since {
                        paid[cause] = Double(event.costMicros) / count
                        add(event, sharedBy: count, failed: lanes[l].events[cause].isError, to: &sums[key, default: Sum()])
                    }
                    since = []
                }
            }
            for (e, cost) in paid { lanes[l].events[e].costMicros = Int(cost.rounded()) }
            for (e, event) in lanes[l].events.enumerated() {
                guard let key = key(event, inMain: lanes[l].isMain) else { continue }
                sums[key]?.items.append(.init(lane: l, event: e, costMicros: event.costMicros))
            }
        }
        return sums.map { key, sum in
            SessionDetail.Cause(kind: key.kind, name: key.name, count: sum.count, errors: sum.errors, costMicros: Int(sum.cost.rounded()),
                                errorCostMicros: Int(sum.errorCost.rounded()), averageContext: sum.calls > 0 ? Int((sum.context / sum.calls).rounded()) : 0,
                                items: sum.items.sorted { (start(lanes, $0), $0.lane, $0.event) < (start(lanes, $1), $1.lane, $1.event) })
        }.sorted { ($1.costMicros, $0.name, $0.kind) < ($0.costMicros, $1.name, $1.kind) }
    }

    private static func start(_ lanes: [SessionDetail.Lane], _ call: SessionDetail.CallCost) -> Date { lanes[call.lane].events[call.event].start }

    private static func add(_ answer: SessionDetail.Event, sharedBy count: Double, failed: Bool, to sum: inout Sum) {
        sum.calls += 1 / count
        sum.cost += Double(answer.costMicros) / count
        sum.context += Double(answer.contextTokens) / count
        if failed { sum.errorCost += Double(answer.costMicros) / count }
    }

    private static func key(_ event: SessionDetail.Event, inMain: Bool) -> Key? {
        switch event.kind {
        case .prompt: return inMain ? Key(kind: .prompt, name: "Your prompts") : Key(kind: .task, name: "Tasks for subagents")
        case .tool: return Key(kind: .tool, name: event.tool ?? "Tool")
        case .compact: return Key(kind: .compact, name: "Compaction")
        case .report: return Key(kind: .report, name: "Subagent reports")
        case .error, .answer: return nil
        }
    }
}
