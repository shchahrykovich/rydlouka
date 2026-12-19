import Charts
import ClaudeUsage
import SwiftUI

/// What the pointer shows over a Claude configuration or Codex in the status bar, as ccop's popover shows it: today
/// and the week as two cards, then this week against the last one.
struct LimitsCard: View {
    var logo: AgentLogo
    var name: String
    var folder: String
    var numbers: ClaudeLimitNumbers
    var todayCaption: String?
    /// When the week started again last; nil when unknown.
    var weekStart: Date?
    var fiveHours: (part: Double, resetsAt: Date)?
    var comparison: WeekComparison?
    /// Said under everything, in secondary text.
    var note: String?
    var failure: String?
    var now: Date

    static func claude(_ configuration: ClaudeConfiguration, model: ClaudeUsageModel, numbers: ClaudeLimitNumbers, now: Date) -> LimitsCard {
        let week = model.weeks[configuration.id]
        let snapshot = model.snapshots[configuration.id]
        let reset = week?.end ?? snapshot?.plan?.limits.week?.resetsAt
        return LimitsCard(logo: .claude, name: configuration.name, folder: configuration.folder, numbers: numbers,
                          todayCaption: week.map { "\(UsageFormat.dollars($0.todayMicros)) of \(UsageFormat.dollars($0.todayLimitMicros)) for today" },
                          weekStart: reset.map { $0.addingTimeInterval(-WeekStatus.length) }, comparison: snapshot?.comparison(now: now),
                          note: week == nil && snapshot?.plan?.isUsedElsewhere == true ? usedElsewhere : nil, failure: model.limitFailures[configuration.id], now: now)
    }

    static let usedElsewhere = "Most of this use is not from sessions on this Mac, so today's part is not known."

    static func codex(_ codex: CodexUsage, limits: CodexLimits?, numbers: ClaudeLimitNumbers, now: Date) -> LimitsCard {
        LimitsCard(logo: .codex, name: "Codex", folder: Self.tilde(codex.home.path), numbers: numbers,
                   todayCaption: limits.map { "\(UsageLimitsView.percent($0.usedToday)) of the week used today" },
                   weekStart: limits.map { $0.weekResetsAt.addingTimeInterval(-WeekStatus.length) },
                   fiveHours: limits.flatMap { limits in limits.fiveHoursResetsAt.map { (limits.fiveHours ?? 0, $0) } },
                   comparison: limits?.comparison,
                   note: limits.map { "Codex last wrote its limits: \(UsageTime.moment($0.readAt, now: now)). It writes them only while it works." },
                   now: now)
    }

    private static func tilde(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                logo.view(size: 14)
                Text(name).fontWeight(.bold)
                Text(folder).foregroundStyle(.secondary)
            }
            if numbers.week == nil, failure == nil { Text("The limits were not read yet.").foregroundStyle(.secondary) }
            if numbers.today != nil || numbers.week != nil {
                HStack(alignment: .top, spacing: 8) {
                    if let today = numbers.today { card("Today", today, caption: todayCaption) }
                    if let part = numbers.week { weekCard(part) }
                }
            }
            if let fiveHours {
                HStack(spacing: 10) {
                    Text("5 hours").foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                    Meter(part: fiveHours.part, color: UsageColor.week(LimitTone(used: fiveHours.part, elapsed: nil)), days: nil).frame(width: 120)
                    Text(UsageLimitsView.percent(fiveHours.part)).fontWeight(.semibold)
                    Text("resets \(UsageTime.clock(fiveHours.resetsAt))").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)
            }
            if let comparison { WeekGraph(comparison: comparison).padding(10).limitsCardBox() }
            if let note { Text(note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let failure { Text(failure).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(12)
        .frame(width: 480, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private func weekCard(_ part: ClaudeLimitNumbers.Number) -> some View {
        let elapsed = weekStart.map { min(1, max(0, now.timeIntervalSince($0) / WeekStatus.length)) }
        let caption = [elapsed.map { "\(UsageLimitsView.percent($0)) of week passed" },
                       weekStart.map { "resets \(UsageTime.reset($0.addingTimeInterval(WeekStatus.length)))" }]
            .compactMap(\.self).joined(separator: " · ")
        return card("Week", part, caption: caption.isEmpty ? nil : caption, days: weekStart.map { DaysOnBar(start: $0, now: now) })
    }

    private func card(_ title: String, _ number: ClaudeLimitNumbers.Number, caption: String?, days: DaysOnBar? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.4).foregroundStyle(.secondary)
                Spacer()
                Text(number.text).font(.system(size: 17, weight: .semibold)).foregroundStyle(number.color)
            }
            Meter(part: number.part, color: number.color, days: days)
            if let caption { Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .limitsCardBox()
    }
}

/// Where the days of the week fall on the Week card's bar, as parts of its width.
private struct DaysOnBar {
    var starts: [Double] = []
    var today: ClosedRange<Double>?

    init(start: Date, now: Date, calendar: Calendar = .current) {
        let end = start.addingTimeInterval(WeekStatus.length)
        func position(_ date: Date) -> Double { min(1, max(0, date.timeIntervalSince(start) / WeekStatus.length)) }
        var day = calendar.startOfDay(for: start)
        while let next = calendar.date(byAdding: .day, value: 1, to: day), day < end {
            if day > start { starts.append(position(day)) }
            if day <= now, now < next { today = position(max(day, start)) ... position(min(next, end)) }
            day = next
        }
    }
}

/// A bar with gaps at the start of each day and today outlined, as on ccop's Week card.
private struct Meter: View {
    let part: Double
    let color: Color
    let days: DaysOnBar?
    private let height: CGFloat = 5

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            ZStack(alignment: .leading) {
                if let today = days?.today {
                    Capsule().strokeBorder(.secondary, lineWidth: 1)
                        .frame(width: width * (today.upperBound - today.lowerBound) + 4, height: height + 4)
                        .offset(x: width * today.lowerBound - 2)
                }
                Capsule().fill(.foreground.opacity(0.12)).frame(height: height)
                Capsule().fill(color).frame(width: max(part > 0 ? 2 : 0, width * min(1, part)), height: height)
                ForEach(days?.starts ?? [], id: \.self) { start in
                    Rectangle().fill(Color(nsColor: .windowBackgroundColor)).frame(width: 1.5, height: height).offset(x: width * start - 0.75)
                }
            }
            .frame(width: width, height: height + 4)
        }
        .frame(height: height + 4)
        .accessibilityHidden(true)
    }
}

/// This week against the last one, as running totals from each reset up to now, in parts of the weekly limit.
struct WeekGraph: View {
    let comparison: WeekComparison

    private struct Mark: Identifiable {
        var isThisWeek: Bool
        var hour: Double
        var part: Double
        var id: String { "\(isThisWeek) \(hour)" }
    }

    var body: some View {
        let top = WeekComparison.axisTop(max(comparison.currentTotal, comparison.previousByNow))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                legend("This week", percent(comparison.currentTotal), isDashed: false)
                if !comparison.previous.isEmpty {
                    legend("Last week", "\(percent(comparison.previousByNow)) by now · \(percent(comparison.previousTotal)) in all", isDashed: true)
                }
            }
            chart(top: top).frame(height: 70)
        }
        .accessibilityElement(children: .combine)
    }

    private func percent(_ part: Double) -> String { UsageLimitsView.percent(part) }

    private var marks: [Mark] {
        comparison.previous.map { Mark(isThisWeek: false, hour: $0.hour, part: $0.part) }
            + comparison.current.map { Mark(isThisWeek: true, hour: $0.hour, part: $0.part) }
    }

    private func chart(top: Double) -> some View {
        let ticks = comparison.axisTicks()
        return Chart {
            ForEach(marks) { mark in
                LineMark(x: .value("Hours", mark.hour), y: .value("Used", mark.part), series: .value("Week", mark.isThisWeek ? "This" : "Last"))
                    .foregroundStyle(mark.isThisWeek ? UsageColor.bar : Color.secondary)
                    .lineStyle(mark.isThisWeek ? StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round) : StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
            }
            if let now = comparison.current.last {
                PointMark(x: .value("Hours", now.hour), y: .value("Used", now.part)).foregroundStyle(UsageColor.bar).symbolSize(22)
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: 0.0 ... comparison.hours)
        .chartYScale(domain: 0.0 ... top)
        .chartXAxis {
            AxisMarks(values: ticks.hours) { value in
                AxisGridLine().foregroundStyle(.separator)
                AxisValueLabel(anchor: .topLeading) {
                    if let hour = value.as(Double.self) {
                        let date = comparison.start.addingTimeInterval(hour * 3600)
                        Text(ticks.byDay ? date.formatted(.dateTime.weekday(.abbreviated)) : UsageTime.clock(date))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [top]) { value in
                AxisGridLine().foregroundStyle(.separator)
                AxisValueLabel(anchor: .topLeading) {
                    if let part = value.as(Double.self) {
                        Text(UsageLimitsView.percent(part)).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func legend(_ title: String, _ value: String, isDashed: Bool) -> some View {
        HStack(spacing: 5) {
            Path { $0.move(to: CGPoint(x: 0, y: 1)); $0.addLine(to: CGPoint(x: 14, y: 1)) }
                .stroke(isDashed ? Color.secondary : UsageColor.bar, style: StrokeStyle(lineWidth: isDashed ? 1.2 : 2, dash: isDashed ? [3, 3] : []))
                .frame(width: 14, height: 2)
            Text("\(Text(title).foregroundStyle(.secondary)) \(Text(value).fontWeight(.semibold))").lineLimit(1)
        }
    }
}

private extension View {
    func limitsCardBox() -> some View {
        background(.foreground.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}
