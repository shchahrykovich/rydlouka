import ClaudeUsage
import SwiftUI

/// The limits in the status bar: for each configuration, how much of today and of the week is used. A click opens
/// its limits in Usage.
struct ClaudeLimitsBar: View {
    let model: ClaudeUsageModel
    /// False while something covers the window's chrome.
    let showsHints: Bool
    let onOpen: (ClaudeConfiguration) -> Void

    var body: some View {
        if !model.inStatusBar.isEmpty {
            ForEach(model.inStatusBar) { item($0) }
            reload
        }
    }

    private func item(_ configuration: ClaudeConfiguration) -> some View {
        let numbers = ClaudeLimitNumbers(week: model.weeks[configuration.id], plan: model.snapshots[configuration.id]?.plan)
        return Button { onOpen(configuration) } label: {
            HStack(spacing: 5) {
                Text(configuration.name).lineLimit(1)
                HStack(spacing: 0) {
                    number(numbers.today)
                    Text("/").opacity(0.6)
                    number(numbers.week)
                }
                .fontWeight(.semibold)
                .monospacedDigit()
            }
            .fixedSize()
            .frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCard(isShown: showsHints) {
            ClaudeLimitsCard(configuration: configuration, week: model.weeks[configuration.id],
                             resets: model.snapshots[configuration.id]?.plan?.limits.week?.resetsAt, numbers: numbers,
                             failure: model.limitFailures[configuration.id])
        }
        .accessibilityLabel(numbers.spoken(configuration.name))
        .accessibilityHint("Opens Usage")
        .accessibilityIdentifier("status-bar-claude-\(configuration.id)")
    }

    private func number(_ number: ClaudeLimitNumbers.Number?) -> some View {
        Text(number?.text ?? "–").foregroundStyle(number?.isNearlyUsed == true ? AnyShapeStyle(UsageColor.nearlyUsed) : AnyShapeStyle(.foreground))
    }

    private var reload: some View {
        let failures = model.inStatusBar.compactMap { configuration in model.limitFailures[configuration.id].map { "\(configuration.name): \($0)" } }
        let hint = model.isReadingLimits ? "Reading the limits…" : (["Reload the limits now"] + failures).joined(separator: "\n")
        return Button { Task { await model.reloadLimits() } } label: {
            SpinningIcon(isSpinning: model.isReadingLimits)
                // not `.foreground`: on an image it stands for the system's label color, not for the bar's
                .foregroundStyle(failures.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(UsageColor.nearlyUsed))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, -6)
        .toolTip(hint, isShown: showsHints)
        .accessibilityLabel("Reload the limits now")
        .accessibilityIdentifier("status-bar-claude-reload")
    }
}

/// The two numbers of one configuration.
struct ClaudeLimitNumbers: Equatable {
    struct Number: Equatable {
        var part: Double
        var isNearlyUsed: Bool
        var text: String { UsageLimitsView.percent(part) }
    }

    var today: Number?
    var week: Number?

    init(week: WeekStatus?, plan: PlanState?) {
        if let week {
            today = Number(part: week.todayPart, isNearlyUsed: week.todayIsNearlyUsed)
            self.week = Number(part: week.usedPart, isNearlyUsed: week.weekIsNearlyUsed)
        } else if let limit = plan?.limits.week {
            self.week = Number(part: limit.usedPercent / 100, isNearlyUsed: limit.usedPercent >= 90)
            // the part of today needs the size of the week in dollars, which an unused week does not tell
            if limit.usedPercent == 0 { today = Number(part: 0, isNearlyUsed: false) }
        }
    }

    func spoken(_ name: String) -> String {
        guard let week else { return "\(name): limits not read yet" }
        return "\(name): " + (today.map { "\($0.text) of today, " } ?? "") + "\(week.text) of the week"
    }
}

/// What the pointer shows over a configuration in the status bar.
private struct ClaudeLimitsCard: View {
    let configuration: ClaudeConfiguration
    let week: WeekStatus?
    let resets: Date?
    let numbers: ClaudeLimitNumbers
    let failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(configuration.name).fontWeight(.bold)
                Text(configuration.folder).foregroundStyle(.secondary)
            }
            if numbers.week == nil, failure == nil { Text("The limits were not read yet.").foregroundStyle(.secondary) }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                if let today = numbers.today {
                    line("Today", today, week.map { "about \(UsageFormat.wholeDollars($0.todayLimitMicros - $0.todayMicros)) left today" } ?? "")
                }
                if let part = numbers.week { line("Week", part, resets.map { "resets \(UsageTime.reset($0))" } ?? "") }
            }
            if let failure { Text(failure).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 340, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private func line(_ name: String, _ number: ClaudeLimitNumbers.Number, _ note: String) -> some View {
        GridRow {
            Text(name)
            UsageBar(part: number.part, color: UsageColor.limit(number.isNearlyUsed), height: 4).frame(width: 60)
            Text(number.text).fontWeight(.bold).gridColumnAlignment(.trailing)
            Text(note).foregroundStyle(.secondary)
        }
    }
}

/// The reload arrow, turning while the limits are read.
private struct SpinningIcon: View {
    let isSpinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if isSpinning, !reduceMotion {
            TimelineView(.animation) { context in
                icon.rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
            }
        } else {
            icon.opacity(isSpinning ? 0.4 : 1)
        }
    }

    private var icon: some View { Image(systemName: "arrow.clockwise") }
}
