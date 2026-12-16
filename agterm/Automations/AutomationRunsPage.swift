import agtermCore
import AppKit
import SwiftUI

/// The page of a job that a workspace shows: its latest runs on the left, the log of the chosen one on the right.
struct AutomationRunsPage: View {
    let job: String
    let center: AutomationCenter
    @Bindable var place: AutomationsPlace
    let store: AppStore
    let actions: AppActions
    /// The run the user chose; nil follows the newest one.
    @State private var chosen: String?
    @State private var onlyFailed = false

    private struct Day: Identifiable {
        let title: String
        var runs: [AutomationRun]
        var id: String { title }
    }

    var body: some View {
        let deeds = AutomationDeeds(center: center, place: place, store: store, actions: actions)
        TimelineView(.periodic(from: .now, by: center.node(job)?.activeRun == nil ? 20 : 1)) { context in
            if let snapshot = center.snapshot, let node = center.node(job) {
                page(node, snapshot, deeds: deeds, now: context.date)
            } else if center.state == .starting {
                UsageNotice(text: "Starting the automations…", isWorking: true)
            } else {
                VStack(spacing: 0) {
                    AutomationsProblem(center: center).padding(.top, 12)
                    UsageNotice(text: "The job \(job) is not in Automations.")
                }
            }
        }
        .font(.system(size: 13))
        .sheet(item: $place.secret) { AutomationSecretSheet(entry: $0, center: center).terminalSheetWindow() }
    }

    private func page(_ node: AutomationNode, _ snapshot: AutomationSnapshot, deeds: AutomationDeeds, now: Date) -> some View {
        let all = snapshot.runs.filter { $0.job == job }
        let runs = onlyFailed ? all.filter(\.hasFailed) : all
        let shown = runs.first { $0.id == chosen } ?? runs.first
        return VStack(alignment: .leading, spacing: 0) {
            header(node, deeds: deeds, now: now)
            AutomationsProblem(center: center)
            AutomationWaits(node: node, snapshot: snapshot, place: place, deeds: deeds).padding(.horizontal, 20).padding(.bottom, 10)
            PageLine()
            if all.isEmpty {
                UsageNotice(text: "No runs yet.")
            } else {
                HStack(spacing: 0) {
                    list(runs, shown: shown?.id, deeds: deeds, now: now).frame(width: 270)
                    Rectangle().opacity(0.08).frame(width: 1)
                    if let shown { log(shown, deeds: deeds, now: now).id(shown.id) } else { Color.clear }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automation-runs-page")
    }

    // MARK: - The job

    private func header(_ node: AutomationNode, deeds: AutomationDeeds, now: Date) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(node.id).font(.system(size: 15, weight: .bold)).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                    AutomationChip(AutomationText.kind(node.job))
                }
                Text(timing(node, now: now)).font(.system(size: 11.5)).opacity(0.65)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Button("Job Settings") { place.show(job); store.setWindowView(.automations) }
                .toolTip("What the job runs, when, and with which limits")
                .accessibilityIdentifier("automation-runs-settings")
            Button("Ask in Chat") { deeds.ask(job) }
            if let run = node.activeRun {
                Button("Stop") { deeds.perform(.cancel(run.id, force: false)) }
            } else {
                Button { deeds.perform(.run(job, early: false)); (chosen, onlyFailed) = (nil, false) } label: { Label("Run Now", systemImage: "play.fill") }
                    .buttonStyle(AutomationButtonStyle(kind: .primary))
                    .accessibilityIdentifier("automation-runs-run")
            }
        }
        .buttonStyle(AutomationButtonStyle())
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(height: 56)
    }

    private func timing(_ node: AutomationNode, now: Date) -> String {
        if node.monitor != nil { return AutomationText.summary(node, now: now).text }
        let next = node.job.enabled ? node.next.map { "next \(AutomationText.when($0, now: now))" } : "off"
        return [AutomationText.capitalized(node.words), next].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: - Its runs

    private func list(_ runs: [AutomationRun], shown: String?, deeds: AutomationDeeds, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Show", selection: $onlyFailed) {
                Text("All").tag(false)
                Text("Failed").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(days(runs, now: now)) { day in
                        Text(day.title).font(.system(size: 12, weight: .semibold)).opacity(0.65).accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, 10)
                            .padding(.top, 10)
                            .padding(.bottom, 3)
                        ForEach(day.runs) { row($0, isShown: $0.id == shown, deeds: deeds, now: now) }
                    }
                    if runs.isEmpty { Text("No run failed.").opacity(0.65).padding(10) }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automation-runs-list")
    }

    private func days(_ runs: [AutomationRun], now: Date) -> [Day] {
        var days: [Day] = []
        for run in runs {
            let title = AutomationText.day(run.at, now: now)
            if days.last?.title == title { days[days.count - 1].runs.append(run) } else { days.append(Day(title: title, runs: [run])) }
        }
        return days
    }

    private func row(_ run: AutomationRun, isShown: Bool, deeds: AutomationDeeds, now: Date) -> some View {
        let line = AutomationShownLine(.run(run), now: now)
        return Button { chosen = run.id } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                AutomationDot(tone: line.tone).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(AutomationText.clock(run.at)).monospacedDigit().fontWeight(.medium)
                        Text(line.result).toned(line.tone)
                    }
                    if let note = line.note { Text(note).font(.system(size: 11.5)).opacity(0.65) }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(line.took).font(.system(size: 11.5)).monospacedDigit().opacity(0.65)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background { RoundedRectangle(cornerRadius: 8).opacity(isShown ? 0.1 : 0) }
            .contentShape(Rectangle())
        }
        .buttonStyle(AutomationRowStyle())
        .accessibilityAddTraits(isShown ? .isSelected : [])
        .accessibilityHint("Shows the log")
    }

    // MARK: - The log

    private func log(_ run: AutomationRun, deeds: AutomationDeeds, now: Date) -> some View {
        let line = AutomationShownLine(.run(run), now: now)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(line.when).fontWeight(.semibold)
                        Text(line.result).toned(line.tone)
                        Text([line.took, run.trigger == .schedule ? "" : line.trigger].filter { !$0.isEmpty }.joined(separator: " · ")).opacity(0.65)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    if let note = line.note { Text(note).font(.system(size: 12)).opacity(0.75).lineLimit(3).textSelection(.enabled) }
                }
                Spacer(minLength: 8)
                Button("Open Terminal") { deeds.openTerminal(run.id) }.toolTip(deeds.terminalTip(run.id))
                if let path = run.log {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                }
            }
            .buttonStyle(AutomationButtonStyle())
            .padding(.leading, 18)
            .padding(.trailing, 16)
            .padding(.vertical, 9)
            PageLine().opacity(0.6)
            AutomationLogText(run: run)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
