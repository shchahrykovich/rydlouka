import ClaudeUsage
import SwiftUI

/// When the model and the tools ran in the main agent and its subagents, and what each prompt took.
struct UsageTimelineView: View {
    let detail: SessionDetail
    @State private var showsAllLanes = false
    @State private var showsAllTurns = false

    private static let shownLanes = 8
    private static let shownTurns = 12

    var body: some View {
        let scale = TimelineScale(detail)
        UsageColumn { room in
            VStack(alignment: .leading, spacing: 12) {
                ForEach(detail.lanes.prefix(showsAllLanes ? detail.lanes.count : Self.shownLanes)) { lane in
                    HStack(spacing: 12) {
                        Text(lane.title).lineLimit(1).usageSecondary().frame(width: 140, alignment: .leading)
                            .help("\(lane.title): \(UsageFormat.dollars(lane.costMicros))\(lane.model.map { ", " + UsageFormat.model($0) } ?? "")")
                        LaneBlocks(events: lane.events, scale: scale)
                    }
                }
                if detail.lanes.count > Self.shownLanes {
                    UsageDisclosure(title: showsAllLanes ? "Show fewer" : "Show \(detail.lanes.count - Self.shownLanes) more", isOpen: $showsAllLanes)
                }
                HStack {
                    if let start = detail.startedAt { Text(moment(start)) }
                    Spacer()
                    if let end = detail.endedAt { Text(moment(end)) }
                }
                .usageSecondary()
                .padding(.leading, 152)
                HStack(spacing: 20) {
                    key("Claude thinks", AnyShapeStyle(.foreground.opacity(0.7)))
                    key("A tool runs", AnyShapeStyle(UsageColor.bar))
                }
                .padding(.leading, 152)
                .help("Long pauses are drawn short")
            }
            turns(shown: room.rows(Self.shownTurns, height: 40))
        }
    }

    private func moment(_ date: Date) -> String {
        let day = UsageTime.day(date)
        return day == "Today" ? UsageTime.clock(date) : "\(day), \(UsageTime.clock(date))"
    }

    private func key(_ name: String, _ style: AnyShapeStyle) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(style).frame(width: 10, height: 10)
            Text(name).usageSecondary()
        }
    }

    private func turns(shown: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            UsageHeading("Your prompts").padding(.bottom, 6)
            ForEach(Array(detail.turns.prefix(showsAllTurns ? detail.turns.count : shown).enumerated()), id: \.offset) { _, turn in
                HStack(spacing: 14) {
                    Text(UsageTime.clock(turn.start)).usageSecondary().frame(width: 60, alignment: .leading)
                    Text(turn.prompt).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(UsageTime.length(turn.end.timeIntervalSince(turn.start))).usageSecondary().lineLimit(1)
                        .frame(width: 80, alignment: .trailing)
                    Text(UsageFormat.dollars(turn.costMicros)).fontWeight(.medium).monospacedDigit().frame(minWidth: 58, alignment: .trailing)
                }
                .frame(height: 38)
                .help("\(turn.prompt)\n\n\(turn.toolCalls) tool calls" + (turn.subagents.isEmpty ? "" : ", \(turn.subagents.count) subagents"))
                .accessibilityElement(children: .combine)
            }
            if detail.turns.count > shown {
                UsageDisclosure(title: showsAllTurns ? "Show fewer" : "Show \(detail.turns.count - shown) more", isOpen: $showsAllTurns)
                    .padding(.top, 8)
            }
        }
    }
}

extension SessionDetail.Lane {
    var title: String { id == Self.main ? "Main agent" : name }
}

private struct LaneBlocks: View {
    let events: [SessionDetail.Event]
    let scale: TimelineScale

    var body: some View {
        Canvas { context, size in
            for event in events where event.kind == .answer || event.kind == .tool {
                let start = scale.place(event.start) * size.width
                let end = scale.place(event.end) * size.width
                let block = Path(CGRect(x: start, y: 0, width: max(1, end - start), height: size.height))
                context.fill(block, with: event.kind == .tool ? .color(UsageColor.bar) : .style(.foreground.opacity(0.7)))
            }
        }
        .frame(height: 22)
        .background(Rectangle().opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}
