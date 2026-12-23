import ClaudeUsage
import SwiftUI

/// How much of the week and of today is used. Limits of several configurations are shown next to each other and
/// never added: each is a limit of its own account.
struct UsageLimitsView: View {
    let model: ClaudeUsageModel
    let configurations: [ClaudeConfiguration]
    @State private var showsTips = false

    var body: some View {
        UsageColumn { room in
            if configurations.count == 1, let week = model.weeks[configurations[0].id] {
                UsageSplit(room: room) {
                    bars(configurations[0])
                    if room.isWide { more }
                } second: {
                    days(week, height: room.chart(150))
                    if !room.isWide { more }
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 64, alignment: .topLeading), count: room.isWide ? 2 : 1),
                          alignment: .leading, spacing: 32) {
                    ForEach(configurations) { configuration in
                        VStack(alignment: .leading, spacing: 18) {
                            if configurations.count > 1 { UsageHeading(configuration.name) }
                            bars(configuration)
                        }
                    }
                }
                more
            }
        }
    }

    @ViewBuilder private var more: some View {
        tips(configurations.count == 1 ? model.snapshots[configurations[0].id]?.plan?.limits.tips ?? [] : [])
        if configurations.contains(where: { model.snapshots[$0.id]?.plan != nil || model.limitFailures[$0.id] != nil }) {
            Button(model.isReadingLimits ? "Reading…" : "Reload Limits Now") { Task { await model.reloadLimits() } }
                .disabled(model.isReadingLimits)
                .accessibilityIdentifier("usage-reload-limits")
        }
    }

    @ViewBuilder private func bars(_ configuration: ClaudeConfiguration) -> some View {
        let failure = model.limitFailures[configuration.id]
        let now = Date()
        if let week = model.weeks[configuration.id] {
            bar("This week", part: week.usedPart, color: UsageColor.week(LimitTone(used: week.usedPart, resetsAt: week.end, now: now)),
                note: "About \(dollars(week.weekMicros - week.usedMicros)) left until \(week.end.formatted(.dateTime.weekday(.wide))), \(UsageTime.clock(week.end))")
            bar("Today", part: week.todayPart, color: UsageColor.limit(week.todayIsNearlyUsed),
                note: "About \(dollars(week.todayLimitMicros - week.todayMicros)) left for today")
        } else if let limit = model.snapshots[configuration.id]?.plan?.limits.week {
            let part = limit.usedPercent / 100
            bar("This week", part: part, color: UsageColor.week(LimitTone(used: part, resetsAt: limit.resetsAt, now: now)),
                note: limit.resetsAt.map { "Resets \(UsageTime.reset($0))" } ?? "")
            if model.snapshots[configuration.id]?.plan?.isUsedElsewhere == true { Text(LimitsCard.usedElsewhere).usageSecondary() }
        } else if failure == nil {
            Text(model.present.contains(configuration.id) ? "The limits were not read yet." : "There is no folder \(configuration.folder).").usageSecondary()
        }
        ForEach(model.snapshots[configuration.id]?.plan?.limits.others(now: now) ?? [], id: \.name) { limit in
            let part = limit.usedPercent / 100
            bar(limit.name, part: part, color: UsageColor.week(limit.isWeek ? LimitTone(used: part, resetsAt: limit.resetsAt, now: now) : LimitTone(used: part, elapsed: nil)),
                note: limit.resetsAt.map { "Resets \(UsageTime.reset($0))" } ?? "")
        }
        if let failure {
            Label(failure, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(.orange)
        }
    }

    private func bar(_ name: String, part: Double, color: Color, note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).fontWeight(.medium)
                Spacer()
                Text(Self.percent(part)).font(.system(size: 20, weight: .semibold)).monospacedDigit()
            }
            UsageBar(part: part, color: color)
            Text(note).usageSecondary()
                .help("Claude Code gives only the percent. The dollars come from the cost of your sessions.")
        }
        .accessibilityElement(children: .combine)
    }

    private func days(_ week: WeekStatus, height: Double) -> some View {
        let most = max(week.days.map(\.costMicros).max() ?? 0, week.dailyShareMicros, 1)
        return VStack(alignment: .leading, spacing: 12) {
            UsageHeading("This week by day")
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(week.days, id: \.start) { day in
                    VStack(spacing: 6) {
                        Text(day.costMicros > 0 ? dollars(day.costMicros) : " ").usageSecondary().lineLimit(1).fixedSize()
                        RoundedRectangle(cornerRadius: 4)
                            .fill(day.costMicros == 0 ? AnyShapeStyle(.foreground.opacity(0.15))
                                : AnyShapeStyle(day.costMicros > week.dailyShareMicros ? UsageColor.nearlyUsed : UsageColor.bar))
                            .frame(height: max(2, height * Double(day.costMicros) / Double(most)))
                        Text(day.isToday ? "Today" : day.start.formatted(.dateTime.weekday(.abbreviated)))
                            .fontWeight(day.isToday ? .semibold : .regular).usageSecondary().lineLimit(1).fixedSize()
                            .frame(height: 16)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(height: height + 48, alignment: .bottom)
            .overlay(alignment: .bottom) {
                Line().stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).opacity(0.55).frame(height: 1)
                    .offset(y: -(22 + height * Double(week.dailyShareMicros) / Double(most)))
            }
            Text("The line is an even daily share: \(dollars(week.dailyShareMicros)).").usageSecondary()
        }
    }

    @ViewBuilder private func tips(_ tips: [UsageLimits.Tip]) -> some View {
        if !tips.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                UsageDisclosure(title: "Tips from Claude Code", isOpen: $showsTips)
                if showsTips {
                    ForEach(tips, id: \.text) { Text("\($0.percent)% \($0.text)").font(.system(size: 13)) }
                }
            }
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }

    nonisolated static func percent(_ part: Double) -> String { "\(Int((part * 100).rounded()))%" }

    private func dollars(_ micros: Int) -> String { UsageFormat.wholeDollars(micros) }
}

private extension UsageLimits.Limit {
    var isWeek: Bool { label == "Current week" }
    var name: String { (isWeek ? "This week" : label) + (scope.map { ", \($0)" } ?? "") }
}
