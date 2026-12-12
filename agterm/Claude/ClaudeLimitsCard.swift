import Charts
import ClaudeUsage
import SwiftUI

/// What the pointer shows over a configuration in the status bar, as ccop's popover shows it: today and the week as
/// two cards, then this week against the last one.
struct ClaudeLimitsCard: View {
    let configuration: ClaudeConfiguration
    let numbers: ClaudeLimitNumbers
    let week: WeekStatus?
    let comparison: WeekComparison?
    let resets: Date?
    let failure: String?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(configuration.name).fontWeight(.bold)
                Text(configuration.folder).foregroundStyle(.secondary)
            }
            if numbers.week == nil, failure == nil { Text("The limits were not read yet.").foregroundStyle(.secondary) }
            if numbers.today != nil || numbers.week != nil {
                HStack(alignment: .top, spacing: 8) {
                    if let today = numbers.today { todayCard(today) }
                    if let part = numbers.week { weekCard(part) }
                }
            }
            if let week, let comparison { WeekGraph(week: week, comparison: comparison).padding(10).limitsCardBox() }
            if let failure { Text(failure).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(12)
        .frame(width: 480, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private func todayCard(_ today: ClaudeLimitNumbers.Number) -> some View {
        card("Today", today, caption: week.map { "\(UsageFormat.dollars($0.todayMicros)) of \(UsageFormat.dollars($0.todayLimitMicros)) for today" })
    }

    private func weekCard(_ part: ClaudeLimitNumbers.Number) -> some View {
        let reset = week?.end ?? resets
        let start = reset?.addingTimeInterval(-WeekStatus.length)
        let elapsed = start.map { min(1, max(0, now.timeIntervalSince($0) / WeekStatus.length)) }
        let caption = [elapsed.map { "\(UsageLimitsView.percent($0)) of week passed" }, reset.map { "resets \(UsageTime.reset($0))" }]
            .compactMap(\.self).joined(separator: " · ")
        return card("Week", part, caption: caption.isEmpty ? nil : caption, days: week.map(DaysOnBar.init))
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
    var starts: [Double]
    var today: ClosedRange<Double>?

    init(_ week: WeekStatus) {
        func position(_ date: Date) -> Double { min(1, max(0, date.timeIntervalSince(week.start) / WeekStatus.length)) }
        starts = week.days.dropFirst().map { position($0.start) }
        today = week.days.first(where: \.isToday).map { position($0.start) ... position($0.end) }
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
private struct WeekGraph: View {
    let week: WeekStatus
    let comparison: WeekComparison

    private struct Mark: Identifiable {
        var isThisWeek: Bool
        var hour: Double
        var part: Double
        var id: String { "\(isThisWeek) \(hour)" }
    }

    var body: some View {
        let top = WeekComparison.axisTop(max(part(comparison.currentTotalMicros), part(comparison.previousByNowMicros)))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                legend("This week", percent(comparison.currentTotalMicros), isDashed: false)
                legend("Last week", "\(percent(comparison.previousByNowMicros)) by now · \(percent(comparison.previousTotalMicros)) in all", isDashed: true)
            }
            chart(top: top).frame(height: 70)
        }
        .accessibilityElement(children: .combine)
    }

    private func part(_ micros: Int) -> Double { Double(micros) / Double(week.weekMicros) }

    private func percent(_ micros: Int) -> String { UsageLimitsView.percent(part(micros)) }

    private var marks: [Mark] {
        comparison.previous.map { Mark(isThisWeek: false, hour: $0.hour, part: part($0.micros)) }
            + comparison.current.map { Mark(isThisWeek: true, hour: $0.hour, part: part($0.micros)) }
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
                PointMark(x: .value("Hours", now.hour), y: .value("Used", part(now.micros))).foregroundStyle(UsageColor.bar).symbolSize(22)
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
