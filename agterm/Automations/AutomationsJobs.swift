import agtermCore
import SwiftUI

/// The jobs, and everything about the chosen one.
struct AutomationsJobs: View {
    let snapshot: AutomationSnapshot
    let place: AutomationsPlace
    let deeds: AutomationDeeds
    let now: Date

    var body: some View {
        let chosen = snapshot.jobs.first { $0.id == place.job } ?? snapshot.jobs.first
        HStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(snapshot.jobs) { node in row(node, isChosen: node.id == chosen?.id) }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
            .frame(width: 316)
            .accessibilityIdentifier("automations-jobs")
            Rectangle().opacity(0.1).frame(width: 1)
            if let chosen {
                AutomationJobDetails(node: chosen, snapshot: snapshot, place: place, deeds: deeds, now: now).id(chosen.id)
            } else {
                Text("No jobs").opacity(0.5).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func row(_ node: AutomationNode, isChosen: Bool) -> some View {
        let (line, time) = (AutomationText.summary(node, now: now), AutomationText.time(node, now: now))
        return Button { place.job = node.id } label: {
            HStack(spacing: 10) {
                AutomationJobGlyph(job: node.job)
                    .frame(width: 30, height: 30)
                    .background { RoundedRectangle(cornerRadius: 7).opacity(0.08) }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(node.id).fontWeight(.semibold)
                        if let tag = AutomationText.tag(node.job) { AutomationChip(tag, color: AutomationColor.button) }
                    }
                    Text(line.text).font(.system(size: 12)).toned(line.tone)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(time.text).font(.system(size: 11.5)).monospacedDigit().toned(time.tone, faint: 0.9)
                    if node.waitsForPermission || node.activeRun?.asks != nil { ActionNeededMark() }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background { RoundedRectangle(cornerRadius: 8).opacity(isChosen ? 0.1 : 0) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(node.job.enabled ? 1 : 0.6)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("automations-job-\(node.id)")
    }
}

/// A job's own icon (`automation icon`), else the letters of its kind.
private struct AutomationJobGlyph: View {
    let job: AutomationJob

    static func image(of job: AutomationJob) -> NSImage? {
        job.icon?.imageName(marked: false, dark: GhosttyApp.shared.terminalThemeIsDark).flatMap(RowIconImages.shared.image(named:))
    }

    var body: some View {
        if let icon = Self.image(of: job) {
            Image(nsImage: icon)
        } else {
            Text(job.kind.glyph).font(.system(size: 11, weight: .bold, design: .monospaced))
        }
    }
}

private struct AutomationJobDetails: View {
    let node: AutomationNode
    let snapshot: AutomationSnapshot
    let place: AutomationsPlace
    let deeds: AutomationDeeds
    let now: Date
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
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    waits
                    when
                    work
                    recent(runs)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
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

    // MARK: - What waits for the user

    @ViewBuilder private var waits: some View {
        let names = Set(job.secretEnv.values).sorted()
        let missing = names.filter { name in !snapshot.secrets.contains { $0.name == name } }
        ForEach(missing, id: \.self) { name in
            box("This job needs a value for the secret \(name).", "key") {
                Button("Set Value…") { place.secret = .init(name: name, isNew: true) }.buttonStyle(AutomationButtonStyle(kind: .attention))
            }
        }
        if node.waitsForPermission, missing.isEmpty {
            box("This job wants to read \(names.count == 1 ? "the secret" : "the secrets") \(names.joined(separator: ", ")). It can do anything with "
                + "\(names.count == 1 ? "it" : "them"), so first read below what it runs.", "key") {
                Button("Allow…") { deeds.allow(job) }.buttonStyle(AutomationButtonStyle(kind: .attention)).accessibilityIdentifier("automations-allow")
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
        .frame(maxWidth: 640)
    }

    // MARK: - The job

    private var when: some View {
        VStack(alignment: .leading, spacing: 5) {
            AutomationHeading("When")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(job.schedule).font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background { RoundedRectangle(cornerRadius: 4).opacity(0.08) }
                    .textSelection(.enabled)
                Text(AutomationText.capitalized(node.words))
            }
            Text(next).font(.system(size: 12)).opacity(0.65)
            if let message = node.monitor?.message { Text("Stopped: \(message).").font(.system(size: 12)).foregroundStyle(AutomationColor.failed) }
        }
    }

    private var next: String {
        guard job.enabled else { return "It is off: it starts only when you run it." }
        guard let schedule = try? AutomationSchedule(job.schedule) else { return "" }
        if schedule.isAlways { return AutomationText.capitalized((job.restart ?? AutomationRestart()).words) + "." }
        if snapshot.status.paused { return "All schedules are paused." }
        guard let first = node.next else { return "No next time yet." }
        func text(_ date: Date) -> String { AutomationText.when(date, now: now) }
        if schedule.isRandom { return "Next: \(text(first)), chosen when the last run ended." }
        if schedule.isOnce { return "The job is removed after this run. Its log stays." }
        var times = [first]
        while times.count < 3, let last = times.last, let more = schedule.next(after: last) { times.append(more) }
        return "Next: " + times.map(text).joined(separator: ", ")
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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { RoundedRectangle(cornerRadius: 6).opacity(0.06) }
            .accessibilityIdentifier("automations-work")
            ForEach(facts, id: \.self) { Text($0).font(.system(size: 12)).opacity(0.75).textSelection(.enabled) }
        }
    }

    private var workText: some View {
        Text(job.command ?? job.prompt ?? "").font(.system(size: 12, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Everything that the permission to read secrets covers must be on the page.
    private var facts: [String] {
        func list(_ values: [String: String], _ sign: String) -> String { values.sorted { $0.key < $1.key }.map { "\($0.key)\(sign)\($0.value)" }.joined(separator: ", ") }
        var facts: [String] = []
        if job.kind != .shell {
            facts.append([job.kind == .claude ? "Permissions: \(job.permissionMode ?? "default")" : nil, "Model: \(job.model ?? "default")"]
                .compactMap { $0 }.joined(separator: " · "))
        }
        if !job.args.isEmpty { facts.append("Arguments: " + job.args.joined(separator: " ")) }
        if !job.env.isEmpty { facts.append("Variables: " + list(job.env, "=")) }
        if !job.secretEnv.isEmpty { facts.append("Secrets: " + list(job.secretEnv, " ← ") + (node.waitsForPermission ? " (waits for your OK)" : " (allowed)")) }
        if node.monitor == nil {
            facts.append("Time limit: \(AutomationText.duration(Double(job.timeout))) · Missed runs: \(job.catchUp ? "caught up once" : "skipped")")
        }
        if !job.note.isEmpty { facts.append(job.note) }
        return facts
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
        .frame(maxWidth: 640, alignment: .leading)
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
                    if let note = shown.note { Text(note).opacity(0.8).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                AutomationLineButtons(line: line, place: place, deeds: deeds)
            }
            .font(.system(size: 12.5))
            .padding(.vertical, 8)
            PageLine().opacity(0.6)
        }
    }
}

/// The texts of a line in a list of runs.
struct AutomationShownLine {
    let when: String
    let took: String
    let trigger: String
    let result: String
    /// What the run or its job said, when the result is one word.
    let note: String?
    let tone: AutomationText.Tone

    init(_ line: AutomationRunLine, now: Date) {
        switch line {
        case .run(let run):
            when = "\(AutomationText.day(run.at, now: now)), \(AutomationText.clock(run.at))"
            took = run.seconds(now: now).map(AutomationText.duration) ?? ""
            trigger = AutomationText.trigger(run)
            tone = AutomationText.tone(run)
            note = run.status.isFinished ? AutomationText.note(run) : nil
            var plain = run
            if note != nil { plain.report?.note = "" }
            result = AutomationText.result(plain)
        case .day(_, let day, let runs, let failed):
            when = AutomationText.day(day, now: now)
            let times = runs.compactMap { $0.seconds(now: now) }.sorted()
            took = times.isEmpty ? "" : "about \(AutomationText.duration(times[times.count / 2]))"
            trigger = ""
            result = AutomationText.count(of: runs.count, failed: failed)
            note = nil
            tone = failed == 0 ? .good : .plain
        }
    }
}

struct AutomationLineButtons: View {
    let line: AutomationRunLine
    let place: AutomationsPlace
    let deeds: AutomationDeeds

    var body: some View {
        HStack(spacing: 6) {
            switch line {
            case .day:
                let isOpen = place.openDays.contains(line.id)
                Button(isOpen ? "Show Less" : "Show All") {
                    if isOpen { place.openDays.remove(line.id) } else { place.openDays.insert(line.id) }
                }
            case .run(let run):
                Button("Log") { place.log = run }
                if deeds.center.node(run.job) != nil { Button("Terminal") { deeds.openTerminal(run.id) }.toolTip(deeds.terminalTip(run.id)) }
            }
        }
        .buttonStyle(AutomationButtonStyle())
    }
}

struct AutomationChip: View {
    let text: String
    var color: Color?

    init(_ text: String, color: Color? = nil) { (self.text, self.color) = (text, color) }

    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .medium)).opacity(0.85)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background { RoundedRectangle(cornerRadius: 4).fill(color.map { AnyShapeStyle($0.opacity(0.25)) } ?? AnyShapeStyle(.foreground.opacity(0.1))) }
            .fixedSize()
    }
}

extension AutomationJob.Kind {
    /// Two letters in the place of an icon.
    var glyph: String {
        switch self {
        case .shell: "$"
        case .claude: "cl"
        case .codex: "cx"
        }
    }
}
