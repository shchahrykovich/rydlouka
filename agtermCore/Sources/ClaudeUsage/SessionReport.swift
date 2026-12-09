import Foundation

public extension SessionDetail {
    /// What one call did, in a few words.
    func label(of call: CallCost) -> String {
        let event = lanes[call.lane].events[call.event]
        if let text = event.text, !text.isEmpty { return text }
        return event.tool.map { ToolRow.server(of: $0)?.tool ?? $0 } ?? "No text"
    }

    /// The session in plain text, for a terminal or for another agent.
    func report(_ session: UsageSession) -> String {
        var lines = [
            session.title.isEmpty ? "Session \(id)" : session.title, "",
            "Cost: \(UsageFormat.dollars(costMicros)) at API prices",
            "Tokens: \(UsageFormat.tokens(session.usage.total)), \(Int((session.usage.cachedPart * 100).rounded()))% of the input from the cache",
            "Model calls: \(session.usage.requests)", "Prompts: \(session.prompts)", "Subagents: \(lanes.count - 1)",
            "Folder: \(session.directory)", "Session: \(id)", "Transcript: \(session.transcript)",
        ]
        if !tips.isEmpty { lines += ["", "How to spend less"] }
        for tip in tips {
            lines += ["- \(tip.title)" + (tip.savingMicros.map { " (could save \(UsageFormat.dollars($0)))" } ?? ""), "  \(tip.detail)"]
        }
        lines += ["", "Where the money went"]
        for cause in causes.prefix(10) {
            lines.append("- \(cause.name): \(UsageFormat.dollars(cause.costMicros)), \(cause.count) \(cause.count == 1 ? "call" : "calls")"
                + (cause.errors > 0 ? ", \(cause.errors) failed" : ""))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
