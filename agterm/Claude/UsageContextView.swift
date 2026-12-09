import ClaudeUsage
import SwiftUI

/// What filled the context over the session, and what was in it at one moment.
struct UsageContextView: View {
    let session: UsageSession
    let detail: SessionDetail
    @State private var laneID = SessionDetail.Lane.main
    /// Index into the lane's `context`; nil stands for the last call.
    @State private var call: Int?
    @State private var showsAll = false

    private static let shownRows = 8

    private var laneIndex: Int { detail.lanes.firstIndex { $0.id == laneID } ?? 0 }

    var body: some View {
        let lane = detail.lanes[laneIndex]
        let points = lane.context
        if points.isEmpty {
            UsageNotice(text: "Claude was not called in this session.")
        } else {
            let chosen = min(call ?? points.count - 1, points.count - 1)
            UsageColumn(spacing: 24) { room in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(UsageFormat.tokens(points[chosen].total)) tokens").font(.system(size: 26, weight: .semibold)).monospacedDigit()
                        Text("Claude read this much at \(UsageTime.clock(points[chosen].at)). Move along the chart to see another moment.").usageSecondary()
                    }
                    Spacer()
                    UsageLanePicker(lanes: detail.lanes, selection: $laneID)
                }
                VStack(alignment: .leading, spacing: 14) {
                    legend(points[chosen])
                    ContextChart(lane: lane, call: Binding { chosen } set: { call = $0 }, height: room.chart(240))
                }
                rows(chosen)
            }
            .onChange(of: laneID) { call = nil }
        }
    }

    private func legend(_ point: SessionDetail.ContextPoint) -> some View {
        HStack(spacing: 20) {
            ForEach(Array(zip(SessionDetail.ContextGroup.allCases, point.groups)).reversed(), id: \.0) { group, tokens in
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 3).fill(UsageColor.group(group)).frame(width: 10, height: 10)
                    Text(group.title).lineLimit(1)
                    Text(UsageFormat.tokens(tokens)).fontWeight(.semibold).monospacedDigit()
                }
                .font(.system(size: 13))
                .accessibilityElement(children: .combine)
            }
        }
        .help("The total is exact, the parts are estimated")
    }

    private func rows(_ call: Int) -> some View {
        let rows = detail.contextRows(lane: laneIndex, call: call, directory: session.directory)
        return VStack(alignment: .leading, spacing: 2) {
            UsageHeading("What took the most space").padding(.bottom, 6)
            ForEach(Array(rows.prefix(showsAll ? 40 : Self.shownRows).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 3).fill(UsageColor.group(row.group)).frame(width: 10, height: 10)
                    Text(row.label).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Text(UsageFormat.tokens(row.tokens)).fontWeight(.medium).monospacedDigit()
                }
                .frame(height: 32)
                .help(row.count > 1 ? "\(row.label)\nAdded \(row.count) times" : row.label)
                .accessibilityElement(children: .combine)
            }
            if rows.count > Self.shownRows {
                UsageDisclosure(title: showsAll ? "Show fewer" : "Show more", isOpen: $showsAll).padding(.top, 8)
            }
        }
    }
}

/// Chooses the main agent or one of its subagents; nothing when there is only one.
struct UsageLanePicker: View {
    let lanes: [SessionDetail.Lane]
    @Binding var selection: String

    var body: some View {
        if lanes.count > 1 {
            UsagePicker(name: "Agent", choices: lanes.map { ($0.id, $0.title) }, selection: $selection)
        }
    }
}

/// The four groups stacked over the model calls of one agent.
private struct ContextChart: View {
    let lane: SessionDetail.Lane
    @Binding var call: Int
    let height: Double

    var body: some View {
        let points = lane.context
        let top = Self.ceiling(points.map(\.total).max() ?? 0)
        HStack(alignment: .top, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Text(UsageFormat.tokens(top)).offset(y: -8)
                Text(UsageFormat.tokens(top / 2)).offset(y: height / 2 - 8)
            }
            .font(.system(size: 12)).opacity(0.66).lineLimit(1).fixedSize()
            VStack(spacing: 8) {
                Canvas { context, size in draw(points, top, &context, size) }
                    .frame(height: height)
                    .overlay { pointer(points.count) }
                    .accessibilityElement()
                    .accessibilityLabel("Context size over \(points.count) model calls")
                    .accessibilityValue("\(UsageFormat.tokens(points[min(call, points.count - 1)].total)) tokens at call \(call + 1)")
                    .accessibilityAdjustableAction { direction in
                        call = direction == .increment ? min(points.count - 1, call + 1) : max(0, call - 1)
                    }
                HStack {
                    if let first = points.first { Text(UsageTime.clock(first.at)) }
                    Spacer()
                    if let last = points.last { Text(UsageTime.clock(last.at)) }
                }
                .usageSecondary()
            }
        }
    }

    private func pointer(_ count: Int) -> some View {
        GeometryReader { space in
            Rectangle().frame(width: 1).offset(x: x(call, count, space.size.width))
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case let .active(place) = phase, count > 1 else { return }
                    let found = Int((place.x / space.size.width * Double(count - 1)).rounded())
                    let next = min(count - 1, max(0, found))
                    if next != call { call = next }
                }
        }
    }

    private func x(_ i: Int, _ count: Int, _ width: Double) -> Double { count > 1 ? Double(i) / Double(count - 1) * width : width / 2 }

    private func draw(_ points: [SessionDetail.ContextPoint], _ top: Int, _ context: inout GraphicsContext, _ size: CGSize) {
        for part in [0.0, 0.5] {
            let line = Path(CGRect(x: 0, y: size.height * part, width: size.width, height: 1))
            context.fill(line, with: .style(.foreground.opacity(0.09)))
        }
        // one call is one column over the whole width
        let points = points.count == 1 ? [points[0], points[0]] : points
        func y(_ tokens: Int) -> Double { size.height * (1 - Double(tokens) / Double(max(1, top))) }
        var lower = [Int](repeating: 0, count: points.count)
        for (g, group) in SessionDetail.ContextGroup.allCases.enumerated() {
            let upper = points.indices.map { lower[$0] + points[$0].groups[g] }
            var area = Path()
            for i in points.indices {
                let place = CGPoint(x: x(i, points.count, size.width), y: y(upper[i]))
                if i == 0 { area.move(to: place) } else { area.addLine(to: place) }
            }
            for i in points.indices.reversed() { area.addLine(to: CGPoint(x: x(i, points.count, size.width), y: y(lower[i]))) }
            area.closeSubpath()
            context.fill(area, with: .color(UsageColor.group(group)))
            lower = upper
        }
        for (i, event) in lane.events.enumerated() where event.kind == .compact {
            guard let after = lane.context.firstIndex(where: { $0.event > i }) else { continue }
            let place = x(after, points.count, size.width)
            let label = context.resolve(Text("Compacted here").font(.system(size: 12)))
            let width = label.measure(in: size).width
            context.draw(label, at: CGPoint(x: min(place + 6, size.width - width), y: 4), anchor: .topLeading)
        }
    }

    /// The next round number above `tokens`.
    static func ceiling(_ tokens: Int) -> Int {
        var step = 10000
        while step * 4 < tokens { step *= 2 }
        return max(step, (tokens + step - 1) / step * step)
    }
}
