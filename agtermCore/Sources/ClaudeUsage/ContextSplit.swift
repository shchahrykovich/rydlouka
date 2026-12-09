import Foundation

/// What fills a lane's context at each model call. The size is exact; the split is estimated from how the size
/// grows between calls: first the previous answer's output, then the prompts and results that came back, by their
/// size. When the context shrinks, everything in it shrinks in proportion.
enum ContextSplit {
    private typealias Group = SessionDetail.ContextGroup

    private struct Live {
        var event: Int?
        var group: SessionDetail.ContextGroup
        var tokens: Int
        var first: Int
    }

    private struct Previous {
        var total: Int
        var output: Int
        var answer: Int
    }

    /// Fills `context` and `contextItems`, and the events' `addedTokens`.
    static func fill(_ lane: inout SessionDetail.Lane) {
        var live: [Live] = []
        var items: [SessionDetail.ContextItem] = []
        var points: [SessionDetail.ContextPoint] = []
        var previous: Previous?
        var startTokens = 0
        var pending: [Int] = []
        var compacted: Int?
        func end(_ ended: [Live], _ last: Int) {
            items += ended.map { .init(event: $0.event, group: $0.group, firstCall: $0.first, lastCall: last, tokens: $0.tokens) }
        }
        for i in lane.events.indices {
            switch lane.events[i].kind {
            case .prompt, .tool, .report: pending.append(i)
            case .compact: compacted = i
            case .error: break
            case .answer:
                guard let usage = lane.events[i].usage else { continue }
                let total = usage.inputTotal
                let call = points.count
                if let previous, let compact = compacted {
                    _ = previous
                    end(live, call - 1)
                    let start = min(startTokens, total)
                    live = [Live(group: .start, tokens: start, first: call), Live(event: compact, group: .conversation, tokens: total - start, first: call)]
                    lane.events[compact].addedTokens = total - start
                } else if let previous, total >= previous.total {
                    let grew = total - previous.total
                    let output = min(previous.output, grew)
                    live.append(Live(event: previous.answer, group: .conversation, tokens: output, first: call))
                    if let shares = split(grew - output, pending.map { weight(lane.events[$0]) }) {
                        for (event, tokens) in zip(pending, shares) {
                            live.append(Live(event: event, group: group(lane.events[event]), tokens: tokens, first: call))
                            lane.events[event].addedTokens = tokens
                        }
                    } else {
                        live.append(Live(group: .tools, tokens: grew - output, first: call))
                    }
                } else if previous != nil {
                    end(live, call - 1)
                    let shares = split(total, live.map(\.tokens)) ?? []
                    live = zip(live, shares).map { Live(event: $0.event, group: $0.group, tokens: $1, first: call) }
                } else {
                    live = [Live(group: .start, tokens: total, first: call)]
                    startTokens = total
                }
                live.removeAll { $0.tokens == 0 }
                var groups = Group.allCases.map { _ in 0 }
                for item in live { groups[Group.allCases.firstIndex(of: item.group)!] += item.tokens }
                points.append(.init(at: lane.events[i].end, event: i, total: total, groups: groups))
                previous = Previous(total: total, output: usage.output, answer: i)
                pending = []
                compacted = nil
            }
        }
        end(live, points.count - 1)
        lane.context = points
        lane.contextItems = items.filter { $0.tokens > 0 }
    }

    private static func group(_ event: SessionDetail.Event) -> SessionDetail.ContextGroup {
        guard event.kind == .tool else { return .conversation }
        return ["Read", "Write", "Edit", "MultiEdit", "NotebookEdit", "Grep", "Glob"].contains(event.tool) ? .files : .tools
    }

    private static func weight(_ event: SessionDetail.Event) -> Int {
        event.kind == .prompt ? event.text?.utf8.count ?? 0 : event.resultBytes ?? 0
    }

    /// `count` split in proportion to `weights`, adding up to exactly `count`; nil when there is nothing to split into.
    static func split(_ count: Int, _ weights: [Int]) -> [Int]? {
        guard !weights.isEmpty else { return nil }
        let sum = weights.reduce(0, +)
        let weights = sum == 0 ? weights.map { _ in 1 } : weights
        let whole = sum == 0 ? weights.count : sum
        var shares = weights.map { weight in
            let (high, low) = count.multipliedFullWidth(by: weight)
            return whole.dividingFullWidth((high, low)).quotient
        }
        // what rounding left goes to the largest
        let largest = weights.indices.max { (weights[$0], -$0) < (weights[$1], -$1) }!
        shares[largest] += count - shares.reduce(0, +)
        return shares
    }
}

public extension SessionDetail {
    /// One file, command or prompt in a context.
    struct ContextRow: Codable, Equatable, Sendable {
        public var label: String
        public var group: ContextGroup
        public var tokens: Int
        /// How many times it was added: a file read three times is one row.
        public var count: Int
    }

    /// What the context of one model call holds, the largest first. The same file or command is one row, and so are
    /// all of Claude's answers.
    func contextRows(lane laneIndex: Int, call: Int, directory: String? = nil) -> [ContextRow] {
        let lane = lanes[laneIndex]
        var rows: [String: ContextRow] = [:]
        for item in lane.contextItems where item.firstCall <= call && call <= item.lastCall {
            let label = label(item, in: lane, directory)
            rows[item.group.rawValue + label, default: ContextRow(label: label, group: item.group, tokens: 0, count: 0)].tokens += item.tokens
            rows[item.group.rawValue + label]?.count += 1
        }
        return rows.values.sorted { ($1.tokens, $0.label) < ($0.tokens, $1.label) }
    }

    private func label(_ item: ContextItem, in lane: Lane, _ directory: String?) -> String {
        guard let event = item.event.map({ lane.events[$0] }) else {
            return item.group == .start ? "Session start: system prompt, tools and CLAUDE.md" : "Other"
        }
        switch event.kind {
        case .answer: return "Claude's answers"
        case .compact: return "Compacted summary"
        case .report: return lanes.first { $0.id == event.agentID }.map { "Report: " + $0.name } ?? "Report of another agent"
        default:
            guard let text = event.text else { return event.tool ?? "Other" }
            guard let directory, !directory.isEmpty, text.hasPrefix(directory + "/") else { return text }
            return String(text.dropFirst(directory.count + 1))
        }
    }
}
