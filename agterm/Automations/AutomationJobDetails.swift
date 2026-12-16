import agtermCore
import SwiftUI

/// One job: what it does on the left, its settings on the right.
struct AutomationJobDetails: View {
    let node: AutomationNode
    let snapshot: AutomationSnapshot
    let place: AutomationsPlace
    let deeds: AutomationDeeds
    let now: Date
    let folders: [String]
    /// The job whose whole prompt is shown; another job opens folded.
    @State private var openWork: String?
    @State private var shownHeight: CGFloat = 0
    @State private var wholeHeight: CGFloat = 0

    private var job: AutomationJob { node.job }
    private static let foldedLines = 12

    var body: some View {
        let runs = snapshot.runs.filter { $0.job == node.id }
        VStack(alignment: .leading, spacing: 0) {
            header
            PageLine()
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        AutomationWaits(node: node, snapshot: snapshot, place: place, deeds: deeds)
                        if let run = node.activeRun { running(run) }
                        about
                        work
                        recent(runs)
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Rectangle().opacity(0.08).frame(width: 1)
                ScrollView { settings.padding(.horizontal, 18).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(width: 264)
                    .background(Color.black.opacity(0.08))
                    .accessibilityIdentifier("automations-settings")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automations-details")
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if let icon = AutomationJobGlyph.image(of: job) { Image(nsImage: icon).accessibilityHidden(true) }
                    Text(node.id).font(.system(size: 15, weight: .bold)).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                    AutomationChip(AutomationText.kind(job))
                }
                Text((job.dir as NSString).abbreviatingWithTildeInPath).font(.system(size: 11.5, design: .monospaced)).opacity(0.65).truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Button("Ask in Chat") { deeds.ask(node.id) }.buttonStyle(AutomationButtonStyle()).accessibilityIdentifier("automations-ask")
            Button("Open Terminal") { deeds.openTerminal(node.id) }.buttonStyle(AutomationButtonStyle()).toolTip(deeds.terminalTip(node.id))
                .accessibilityIdentifier("automations-terminal")
            if let run = node.activeRun {
                Button("Stop") { deeds.perform(.cancel(run.id, force: false)) }.buttonStyle(AutomationButtonStyle())
            } else {
                Button { deeds.perform(.run(node.id, early: false)) } label: { Label("Run Now", systemImage: "play.fill") }
                    .buttonStyle(AutomationButtonStyle(kind: .primary))
                    .accessibilityIdentifier("automations-run")
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(height: 56)
    }

    // MARK: - What it does

    /// The run in progress, with the part of its time limit it used.
    private func running(_ run: AutomationRun) -> some View {
        let shown = AutomationShownLine(.run(run), now: now)
        let seconds = run.seconds(now: now)
        let limit = node.monitor == nil ? Double(job.timeout) : nil
        let color = AutomationColor.tone(shown.tone) ?? AutomationColor.running
        return HStack(spacing: 12) {
            AutomationDot(tone: shown.tone)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Text(shown.result).fontWeight(.semibold).foregroundStyle(color)
                    if run.started != nil { Text("· since \(AutomationText.clock(run.at))") }
                    if let seconds { Text("· " + AutomationText.duration(seconds) + (limit.map { " of \(AutomationText.duration($0))" } ?? "")) }
                }
                .monospacedDigit()
                .lineLimit(1)
                if let seconds, let limit {
                    ProgressView(value: min(seconds, limit), total: limit).progressViewStyle(.linear).tint(color).controlSize(.small)
                        .accessibilityLabel("Part of the time limit")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Log") { place.log = run }.buttonStyle(AutomationButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background { RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.1)) }
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.25)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automations-running")
    }

    @ViewBuilder private var about: some View {
        if !job.note.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                AutomationHeading("About")
                Text(job.note).lineSpacing(4).opacity(0.9).frame(maxWidth: 560, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private var work: some View {
        VStack(alignment: .leading, spacing: 6) {
            AutomationHeading("What runs")
            let isOpen = openWork == node.id
            VStack(alignment: .leading, spacing: 6) {
                workText.lineLimit(isOpen ? nil : Self.foldedLines)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                    // the whole text, measured at the same width, tells whether the folded one hides lines
                    .background(alignment: .topLeading) {
                        workText.lineLimit(nil).hidden().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wholeHeight = $0 }
                    }
                if isOpen || wholeHeight > shownHeight + 1 {
                    Button(isOpen ? "Show less" : "Show more") { openWork = isOpen ? nil : node.id }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                        .accessibilityIdentifier("automations-work-more")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.18)) }
            .accessibilityIdentifier("automations-work")
        }
    }

    private var workText: some View {
        Text(job.command ?? job.prompt ?? "").font(.system(size: 12.5, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func recent(_ runs: [AutomationRun]) -> some View {
        let lines = AutomationRunLine.lines(runs)
        return VStack(alignment: .leading, spacing: 0) {
            AutomationHeading("Recent runs").padding(.bottom, 4)
            if lines.isEmpty { Text("No runs yet.").font(.system(size: 12)).opacity(0.65) }
            ForEach(lines.prefix(20)) { line in
                entry(line)
                if case .day(_, _, let all, _) = line, place.openDays.contains(line.id) {
                    ForEach(all.filter { !$0.hasFailed }) { entry(.run($0)).padding(.leading, 18) }
                }
            }
            if lines.count > 20 {
                Button("Show All Runs") { place.tab = .runs }.buttonStyle(AutomationButtonStyle()).padding(.top, 10)
            }
        }
    }

    private func entry(_ line: AutomationRunLine) -> some View {
        let shown = AutomationShownLine(line, now: now)
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                AutomationDot(tone: shown.tone).padding(.top, 5)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(shown.when)
                        Text(shown.result).toned(shown.tone)
                        Text(shown.took).opacity(0.65)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    if let note = shown.note { Text(note).opacity(0.7).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                AutomationLineButtons(line: line, place: place, deeds: deeds)
            }
            .font(.system(size: 12.5))
            .padding(.vertical, 8)
            PageLine().opacity(0.6)
        }
    }

    // MARK: - Its settings

    /// Everything that the permission to read secrets covers is here.
    private var settings: some View {
        VStack(alignment: .leading, spacing: 18) {
            field("Schedule") {
                Text(AutomationText.capitalized(node.words)).fixedSize(horizontal: false, vertical: true)
                Text(job.schedule).font(.system(size: 11.5, design: .monospaced)).opacity(0.75)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background { RoundedRectangle(cornerRadius: 4).opacity(0.08) }
                    .textSelection(.enabled)
                if let message = node.monitor?.message { Text("Stopped: \(message).").foregroundStyle(AutomationColor.failed) }
            }
            field("Next") { Text(next).fixedSize(horizontal: false, vertical: true) }
            if node.monitor == nil {
                HStack(alignment: .top, spacing: 20) {
                    field("Time limit") { Text(AutomationText.duration(Double(job.timeout))) }
                    field("Missed runs") { Text(job.catchUp ? "Caught up once" : "Skipped") }
                }
            }
            if job.kind != .shell {
                HStack(alignment: .top, spacing: 20) {
                    field("Model") { Text(job.model ?? "Default") }
                    if job.kind == .claude { field("Permissions") { Text(job.permissionMode ?? "Default") } }
                }
            }
            if !job.args.isEmpty { field("Arguments") { Text(job.args.joined(separator: " ")).font(.system(size: 11.5, design: .monospaced)) } }
            if !job.env.isEmpty {
                field("Variables") { pairs(job.env, "= ") }
            }
            if !job.secretEnv.isEmpty {
                field("Secrets", note: node.waitsForPermission ? ("Waits for your OK", AutomationText.Tone.attention) : ("Allowed", .good)) {
                    pairs(job.secretEnv, "← ")
                }
            }
            Rectangle().opacity(0.08).frame(height: 1)
            field("Folder") {
                AutomationFolderMenu(node: node, folders: folders, place: place, deeds: deeds, title: job.folder ?? "None")
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Folder")
                    .accessibilityIdentifier("automations-folder")
            }
        }
        .font(.system(size: 12.5))
        .textSelection(.enabled)
    }

    private func field(_ title: String, note: (String, AutomationText.Tone)? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 11.5)).opacity(0.6).accessibilityAddTraits(.isHeader)
                if let note {
                    Spacer(minLength: 4)
                    Text(note.0).font(.system(size: 11)).toned(note.1)
                }
            }
            content()
        }
    }

    /// Each name over its value, so a long one wraps instead of running into the next.
    private func pairs(_ values: [String: String], _ sign: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(values.sorted { $0.key < $1.key }, id: \.key) { name, value in
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                    Text(sign + value).opacity(0.65)
                }
                .font(.system(size: 11.5, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var next: String {
        guard job.enabled else { return "It is off: it starts only when you run it." }
        guard let schedule = try? AutomationSchedule(job.schedule) else { return "" }
        if schedule.isAlways { return AutomationText.capitalized((job.restart ?? AutomationRestart()).words) + "." }
        if snapshot.status.paused { return "All schedules are paused." }
        guard let first = node.next else { return "No next time yet." }
        func text(_ date: Date) -> String { AutomationText.when(date, now: now) }
        if schedule.isRandom { return "\(text(first)), chosen when the last run ended." }
        if schedule.isOnce { return "\(text(first)). The job is removed after this run; its log stays." }
        var times = [first]
        while times.count < 3, let last = times.last, let more = schedule.next(after: last) { times.append(more) }
        return times.map(text).joined(separator: "\n")
    }
}

/// What a job waits for: the value of a secret, the permission to read one, or an answer to its agent.
struct AutomationWaits: View {
    let node: AutomationNode
    let snapshot: AutomationSnapshot
    let place: AutomationsPlace
    let deeds: AutomationDeeds

    @ViewBuilder var body: some View {
        let names = Set(node.job.secretEnv.values).sorted()
        let missing = names.filter { name in !snapshot.secrets.contains { $0.name == name } }
        ForEach(missing, id: \.self) { name in
            box("This job needs a value for the secret \(name).", "key") {
                Button("Set Value…") { place.secret = .init(name: name, isNew: true) }.buttonStyle(AutomationButtonStyle(kind: .attention))
            }
        }
        if node.waitsForPermission, missing.isEmpty {
            box("This job wants to read \(names.count == 1 ? "the secret" : "the secrets") \(names.joined(separator: ", ")). It can do anything with "
                + "\(names.count == 1 ? "it" : "them"), so first read what it runs.", "key") {
                Button("Allow…") { deeds.allow(node.job) }.buttonStyle(AutomationButtonStyle(kind: .attention)).accessibilityIdentifier("automations-allow")
            }
        }
        if let run = node.activeRun, let asks = run.asks {
            box("It waits for your permission: \(asks)", "hand.raised") {
                Button("Open Terminal") { deeds.openTerminal(run.id) }.buttonStyle(AutomationButtonStyle(kind: .attention))
            }
        }
    }

    private func box(_ text: String, _ symbol: String, @ViewBuilder button: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(RouterColor.attention).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            button()
        }
        .attentionBox()
    }
}
