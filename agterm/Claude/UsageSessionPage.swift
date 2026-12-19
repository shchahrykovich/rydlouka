import AppKit
import ClaudeUsage
import SwiftUI

/// One opened session: its summary, timeline, context and transcript.
struct UsageSessionPage: View {
    let session: UsageSession
    let model: ClaudeUsageModel
    @Bindable var navigation: UsageNavigation
    let actions: AppActions
    @State private var detail: SessionDetail?
    @State private var failure: String?
    @State private var reads = 0

    private struct Request: Hashable {
        var updatedAt: Date
        var reads: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    title.frame(minWidth: 160)
                    UsageTabs(selection: $navigation.sessionTab, spacing: 18)
                    buttons
                }
                .frame(height: 52)
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        title
                        buttons
                    }
                    .frame(height: 44)
                    UsageTabs(selection: $navigation.sessionTab, spacing: 18).frame(height: 40)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 20)
            PageLine()
            if let detail {
                switch navigation.sessionTab {
                case .summary: UsageSummaryView(session: session, detail: detail, week: model.weeks[session.configuration])
                case .timeline: UsageTimelineView(detail: detail)
                case .context: UsageContextView(session: session, detail: detail)
                case .transcript: UsageTranscriptView(session: session, detail: detail)
                }
            } else {
                UsageNotice(text: failure ?? "Reading the session…", isWorking: failure == nil)
            }
        }
        .task(id: Request(updatedAt: session.updatedAt, reads: reads)) {
            let session = session
            let found = await Background.run(.userInitiated) { Result { try SessionReader.detail(id: session.id, transcript: session.transcript) } }
            guard !Task.isCancelled else { return }
            switch found {
            case let .success(value): (detail, failure) = (value, nil)
            case let .failure(error): failure = error.localizedDescription
            }
        }
    }

    private var title: some View {
        HStack(spacing: 8) {
            Button { _ = navigation.goBack() } label: {
                Image(systemName: "chevron.left").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back to the sessions")
            .accessibilityLabel("Back to the sessions")
            .accessibilityIdentifier("usage-back")
            Text(session.title.isEmpty ? "No title" : session.title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(session.title)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var buttons: some View {
        let open = actions.terminalSession(of: model.running[session.id])
        return HStack(spacing: 8) {
            if let open {
                Button("Go to Session") { actions.show(terminalSession: open) }
            } else {
                Button("Resume") { resume() }
                    .disabled(!actions.canOpenClaudeSession || model.running[session.id] != nil)
                    .help(model.running[session.id] == nil ? "Opens the session again in a new terminal" : "The session is open in another program")
            }
            Menu {
                Button("Refresh") { reads += 1 }
                Divider()
                Button("Copy for Agent") { copy(detail?.report(session) ?? "") }.disabled(detail == nil)
                Button("Copy Resume Command") { copy(configuration.resumeCommand(session.id)) }
                Button("Show Transcript in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.transcript)])
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More actions")
        }
        .fixedSize()
    }

    private var configuration: ClaudeConfiguration { model.configurations[session.configuration] ?? .standard }

    private func resume() { actions.resume(session, with: configuration) }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// What the session cost, how to spend less, and where the money went.
struct UsageSummaryView: View {
    let session: UsageSession
    let detail: SessionDetail
    let week: WeekStatus?
    @State private var openCause: String?
    @State private var showsAllTips = false
    @State private var showsAllCauses = false
    @State var showsDetails = false

    private static let shownTips = 3
    private static let shownCauses = 6

    var body: some View {
        UsageColumn(spacing: 32) { room in
            VStack(alignment: .leading, spacing: 4) {
                Text(UsageFormat.dollars(detail.costMicros)).font(.system(size: 34, weight: .semibold)).monospacedDigit()
                    .help("What the same model calls cost at API prices")
                if let share { Text(share).usageSecondary() }
            }
            if detail.tips.isEmpty {
                if !detail.causes.isEmpty { causes(shown: room.rows(Self.shownCauses)) }
                details
            } else {
                UsageSplit(room: room, spacing: 32) {
                    tips
                    if room.isWide { details }
                } second: {
                    if !detail.causes.isEmpty { causes(shown: room.rows(Self.shownCauses)) }
                    if !room.isWide { details }
                }
            }
        }
        .textSelection(.enabled)
    }

    private var share: String? {
        guard let week, week.weekMicros > 0 else { return nil }
        let part = Double(detail.costMicros) / Double(week.weekMicros)
        return part < 0.01 ? "Less than 1% of your weekly limit" : "\(UsageLimitsView.percent(part)) of your weekly limit"
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 16) {
            UsageHeading("How to spend less")
            ForEach(Array(detail.tips.prefix(showsAllTips ? detail.tips.count : Self.shownTips).enumerated()), id: \.offset) { _, tip in
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(tip.savingMicros.map { "Save \(UsageFormat.dollars($0))" } ?? UsageFormat.dollars(tip.costMicros))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(tip.savingMicros == nil ? AnyShapeStyle(.foreground) : AnyShapeStyle(UsageColor.good))
                        .frame(width: 92, alignment: .leading)
                        .help(tip.savingMicros == nil ? "What this part of the session cost" : "What the change could save")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tip.title).fontWeight(.medium)
                        Text(tip.detail).usageSecondary().lineSpacing(2)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if detail.tips.count > Self.shownTips {
                UsageDisclosure(title: showsAllTips ? "Show fewer" : "Show \(detail.tips.count - Self.shownTips) more", isOpen: $showsAllTips)
            }
        }
    }

    private func causes(shown: Int) -> some View {
        let most = max(1, detail.causes[0].costMicros)
        return VStack(alignment: .leading, spacing: 2) {
            UsageHeading("Where the money went").padding(.bottom, 6)
            ForEach(detail.causes.prefix(showsAllCauses ? detail.causes.count : shown), id: \.name) { cause in
                Button { openCause = openCause == cause.name ? nil : cause.name } label: {
                    UsageCostRow(name: ToolRow.server(of: cause.name).map { "\($0.server): \($0.tool)" } ?? cause.name,
                                 part: Double(cause.costMicros) / Double(most), cost: cause.costMicros)
                }
                .buttonStyle(UsageRowStyle())
                .help("\(cause.count) \(cause.count == 1 ? "call" : "calls")\(cause.errors > 0 ? ", \(cause.errors) failed" : ""). Click to see the costliest.")
                if openCause == cause.name { calls(cause) }
            }
            if detail.causes.count > shown {
                UsageDisclosure(title: showsAllCauses ? "Show fewer" : "Show \(detail.causes.count - shown) more", isOpen: $showsAllCauses)
                    .padding(.top, 8)
            }
        }
    }

    private func calls(_ cause: SessionDetail.Cause) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(cause.items.sorted { $0.costMicros > $1.costMicros }.prefix(5).enumerated()), id: \.offset) { _, call in
                HStack(spacing: 12) {
                    Text(detail.label(of: call)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(UsageFormat.dollars(call.costMicros)).monospacedDigit()
                }
                .usageSecondary()
            }
        }
        .padding(.leading, 206)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            UsageDisclosure(title: showsDetails ? "Hide details" : "Show details", isOpen: $showsDetails)
            if showsDetails { facts }
        }
    }

    private var facts: some View {
        let subagents = detail.lanes.dropFirst()
        let calls = detail.lanes.reduce(0) { $0 + $1.usage.requests }
        // not a Grid: beside a second column it takes the height of unwrapped lines, and the last ones are cut off
        return VStack(alignment: .leading, spacing: 10) {
            line("Tokens", "\(UsageFormat.tokens(session.usage.total)), \(UsageLimitsView.percent(session.usage.cachedPart)) of the input came from the cache")
            line("Model calls", subagents.isEmpty ? "\(calls)" : "\(calls): \(detail.lanes[0].usage.requests) main, \(calls - detail.lanes[0].usage.requests) in \(subagents.count) "
                + (subagents.count == 1 ? "subagent" : "subagents"))
            line("Models", models)
            if let start = detail.startedAt, let end = detail.endedAt {
                line("Time", "\(start.formatted(date: .abbreviated, time: .shortened)) to "
                    + (Calendar.current.isDate(start, inSameDayAs: end) ? UsageTime.clock(end) : end.formatted(date: .abbreviated, time: .shortened)))
            }
            line("Prompts", "\(session.prompts)")
            line("Folder", (session.directory as NSString).abbreviatingWithTildeInPath + (session.branch.map { ", branch \($0)" } ?? ""))
            line("Session ID", session.id)
        }
    }

    private var models: String {
        var costs: [String: Int] = [:]
        for lane in detail.lanes {
            for event in lane.events where event.kind == .answer {
                if let model = event.model { costs[UsageFormat.model(model), default: 0] += event.costMicros }
            }
        }
        return costs.sorted { $0.value > $1.value }.map { "\($0.key) \(UsageFormat.dollars($0.value))" }.joined(separator: ", ")
    }

    private func line(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(name).usageSecondary().frame(width: 114, alignment: .leading)
            Text(value).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
