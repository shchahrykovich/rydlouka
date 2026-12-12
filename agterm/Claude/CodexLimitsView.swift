import ClaudeUsage
import SwiftUI

/// Usage › Limits for Codex: the week, today and the last five hours, from what Codex last wrote into its session files.
struct CodexLimitsView: View {
    let codex: CodexUsage

    var body: some View {
        let now = Date()
        UsageColumn { _ in
            if let limits = codex.limits(now: now) {
                VStack(alignment: .leading, spacing: 18) {
                    bar("This week", part: limits.week, color: UsageColor.week(LimitTone(used: limits.week, resetsAt: limits.weekResetsAt, now: now)),
                        note: "Resets \(UsageTime.reset(limits.weekResetsAt))")
                    bar("Today", part: limits.today, color: UsageColor.today(limits.today),
                        note: "\(UsageLimitsView.percent(limits.usedToday)) of the week used today")
                    if let part = limits.fiveHours, let reset = limits.fiveHoursResetsAt {
                        bar("5 hours", part: part, color: UsageColor.week(LimitTone(used: part, elapsed: nil)), note: "Resets \(UsageTime.clock(reset))")
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                WeekGraph(comparison: limits.comparison).frame(maxWidth: 560)
                Text("Codex last wrote its limits: \(UsageTime.moment(limits.readAt, now: now)). It writes them only while it works.").usageSecondary()
            } else {
                Text("Codex has not written its limits on this Mac yet.").usageSecondary()
            }
        }
    }

    private func bar(_ name: String, part: Double, color: Color, note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).fontWeight(.medium)
                Spacer()
                Text(UsageLimitsView.percent(part)).font(.system(size: 20, weight: .semibold)).monospacedDigit()
            }
            UsageBar(part: part, color: color)
            Text(note).usageSecondary()
        }
        .accessibilityElement(children: .combine)
    }
}
