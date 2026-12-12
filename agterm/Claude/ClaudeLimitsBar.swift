import ClaudeUsage
import SwiftUI

/// The limits in the status bar: for each Claude configuration and for Codex, its logo and how much of today and of
/// the week is used. The name is in the hint. A click opens its limits in Usage.
struct ClaudeLimitsBar: View {
    let model: ClaudeUsageModel
    /// False while something covers the window's chrome.
    let showsHints: Bool
    /// Takes a configuration's id, or `CodexUsage.configurationID`.
    let onOpen: (String) -> Void

    var body: some View {
        if !model.inStatusBar.isEmpty || model.codex != nil {
            ForEach(model.inStatusBar) { configuration in
                let now = Date()
                let numbers = ClaudeLimitNumbers(week: model.weeks[configuration.id], plan: model.snapshots[configuration.id]?.plan, now: now)
                item(configuration.id, .claude, name: configuration.name, numbers: numbers) {
                    LimitsCard.claude(configuration, model: model, numbers: numbers, now: now)
                }
            }
            if let codex = model.codex {
                let now = Date()
                let limits = codex.limits(now: now)
                let numbers = ClaudeLimitNumbers(codex: limits, now: now)
                item(CodexUsage.configurationID, .codex, name: "Codex", numbers: numbers) {
                    LimitsCard.codex(codex, limits: limits, numbers: numbers, now: now)
                }
            }
            reload
        }
    }

    private func item(_ id: String, _ logo: AgentLogo, name: String, numbers: ClaudeLimitNumbers, card: @escaping () -> LimitsCard) -> some View {
        Button { onOpen(id) } label: {
            HStack(spacing: 5) {
                logo.view()
                LimitBatteryView(today: numbers.today, week: numbers.week)
            }
            .fixedSize()
            .frame(height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverCard(isShown: showsHints) { card() }
        .accessibilityLabel(numbers.spoken(name))
        .accessibilityHint("Opens Usage")
        .accessibilityIdentifier("status-bar-claude-\(id)")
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
        var color: Color
        var text: String { UsageLimitsView.percent(part) }
    }

    var today: Number?
    var week: Number?

    init(week: WeekStatus?, plan: PlanState?, now: Date) {
        if let week {
            today = Number(part: week.todayPart, color: UsageColor.today(week.todayPart))
            self.week = Number(part: week.usedPart, color: UsageColor.week(LimitTone(used: week.usedPart, resetsAt: week.end, now: now)))
        } else if let limit = plan?.limits.week {
            let part = limit.usedPercent / 100
            self.week = Number(part: part, color: UsageColor.week(LimitTone(used: part, resetsAt: limit.resetsAt, now: now)))
            // the part of today needs the size of the week in dollars, which an unused week does not tell
            if limit.usedPercent == 0 { today = Number(part: 0, color: UsageColor.today(0)) }
        }
    }

    init(codex: CodexLimits?, now: Date) {
        guard let codex else { return }
        today = Number(part: codex.today, color: UsageColor.today(codex.today))
        week = Number(part: codex.week, color: UsageColor.week(LimitTone(used: codex.week, resetsAt: codex.weekResetsAt, now: now)))
    }

    func spoken(_ name: String) -> String {
        guard let week else { return "\(name): limits not read yet" }
        return "\(name): " + (today.map { "\($0.text) of today, " } ?? "") + "\(week.text) of the week"
    }
}

/// ccop's menu bar battery lying on its side, cap to the right: today fills the top half and the week the bottom
/// one, from the left, in 5 blocks each. A half with no number stays unlit.
private struct LimitBatteryView: View {
    let today: ClaudeLimitNumbers.Number?
    let week: ClaudeLimitNumbers.Number?

    var body: some View {
        // Drawn in a 22×16 box; the halves are split by a slanted line, as in ccop.
        Canvas { context, size in
            let k = size.height / 16
            func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            func polygon(_ points: [(Double, Double)]) -> Path {
                Path { $0.addLines(points.map { point($0.0, $0.1) }); $0.closeSubpath() }
            }
            let halves = [(polygon([(2.5, 3.4), (2.5, 5.25), (17.7, 9.05), (17.7, 3.4)]), today),
                          (polygon([(2.5, 6.95), (2.5, 12.6), (17.7, 12.6), (17.7, 10.75)]), week)]
            for (shape, number) in halves {
                let lit = number.map { LimitBattery.lit($0.part) } ?? 0
                var half = context
                half.clip(to: shape)
                for block in 0 ..< LimitBattery.blocks {
                    let rect = CGRect(x: (2.5 + Double(block) * 3.24) * k, y: 3.4 * k, width: 2.24 * k, height: 9.2 * k)
                    if block < lit, let number {
                        half.fill(Path(rect), with: .color(number.color))
                    } else {
                        half.fill(Path(rect), with: .style(.foreground.opacity(0.2)))
                    }
                }
            }
            let line = StrokeStyle(lineWidth: 1.1 * k)
            context.stroke(Path { $0.move(to: point(0.6, 5.625)); $0.addLine(to: point(19.6, 10.375)) }, with: .foreground, style: line)
            context.stroke(Path(roundedRect: CGRect(x: 0.6 * k, y: 1.5 * k, width: 19 * k, height: 13 * k), cornerRadius: 2.5 * k),
                           with: .foreground, style: line)
            context.fill(Path(roundedRect: CGRect(x: 19.9 * k, y: 5.5 * k, width: 1.7 * k, height: 5 * k), cornerRadius: 0.8 * k),
                         with: .style(.foreground.opacity(0.8)))
        }
        .frame(width: 22, height: 16)
        .accessibilityHidden(true)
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
