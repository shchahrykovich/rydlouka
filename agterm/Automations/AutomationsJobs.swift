import agtermCore
import SwiftUI

/// The jobs in their folders, and everything about the chosen one.
struct AutomationsJobs: View {
    let snapshot: AutomationSnapshot
    @Bindable var place: AutomationsPlace
    let deeds: AutomationDeeds
    let now: Date

    var body: some View {
        let chosen = snapshot.jobs.first { $0.id == place.job } ?? snapshot.jobs.first
        let folders = AutomationFolders.names(snapshot.jobs)
        let shown = snapshot.jobs.filter { node in
            PageSearchField.matches(place.jobQuery, in: [node.id, node.job.folder ?? "", node.words, node.job.note])
        }
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                PageSearchField(prompt: "Filter", query: $place.jobQuery, label: "Filter the jobs", identifier: "automations-jobs-filter",
                                fillsWidth: true)
                    .padding(.horizontal, 8)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(AutomationFolders.groups(shown)) { group in
                            folder(group, hasFolders: !folders.isEmpty, chosen: chosen?.id, folders: folders)
                        }
                        if shown.isEmpty { Text("No jobs match.").opacity(0.65).padding(12) }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
            }
            .frame(width: 316)
            .accessibilityIdentifier("automations-jobs")
            Rectangle().opacity(0.1).frame(width: 1)
            if let chosen {
                AutomationJobDetails(node: chosen, snapshot: snapshot, place: place, deeds: deeds, now: now, folders: folders).id(chosen.id)
            } else {
                Text("No jobs").opacity(0.5).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func folder(_ group: AutomationFolderGroup, hasFolders: Bool, chosen: String?, folders: [String]) -> some View {
        let isOpen = group.name.map { !place.closedFolders.contains($0) || !place.jobQuery.isEmpty } ?? true
        if let name = group.name {
            Button {
                if place.closedFolders.contains(name) { place.closedFolders.remove(name) } else { place.closedFolders.insert(name) }
            } label: {
                folderHeader(name, group.jobs, isOpen: isOpen)
            }
            .buttonStyle(.plain)
            .disabled(!place.jobQuery.isEmpty)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier("automations-folder-\(name)")
        } else if hasFolders {
            Rectangle().opacity(0.08).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 8)
        }
        if isOpen {
            ForEach(group.jobs) { node in
                row(node, isChosen: node.id == chosen, folders: folders).padding(.leading, group.name == nil ? 0 : 12)
            }
        }
    }

    /// A closed folder still shows what runs or waits in it.
    private func folderHeader(_ name: String, _ jobs: [AutomationNode], isOpen: Bool) -> some View {
        let running = jobs.count(where: { $0.activeRun != nil && $0.monitor == nil })
        return HStack(spacing: 7) {
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.6).rotationEffect(.degrees(isOpen ? 90 : 0))
            Image(systemName: "folder").font(.system(size: 12)).opacity(0.7)
            Text(name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            if !isOpen {
                if running > 0 { Text("\(running) running").font(.system(size: 11.5)).foregroundStyle(AutomationColor.running) }
                if jobs.contains(where: { $0.waitsForPermission || $0.activeRun?.asks != nil }) { ActionNeededMark() }
            }
            Text("\(jobs.count)").font(.system(size: 11.5)).monospacedDigit().opacity(0.6)
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
    }

    private func row(_ node: AutomationNode, isChosen: Bool, folders: [String]) -> some View {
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
        .onDrag { AutomationDrag.provider(node.id) }
        .opacity(node.job.enabled ? 1 : 0.6)
        .contextMenu { AutomationJobMenu(node: node, folders: folders, place: place, deeds: deeds) }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("automations-job-\(node.id)")
    }
}

/// What a job's context menu does: the buttons of its page, and its folder.
struct AutomationJobMenu: View {
    let node: AutomationNode
    let folders: [String]
    let place: AutomationsPlace
    let deeds: AutomationDeeds

    var body: some View {
        if let run = node.activeRun {
            Button("Stop") { deeds.perform(.cancel(run.id, force: false)) }
        } else {
            Button("Run Now") { deeds.perform(.run(node.id, early: false)) }
        }
        Button("Open Terminal") { deeds.openTerminal(node.id) }
        Button("Ask in Chat") { deeds.ask(node.id) }
        Divider()
        AutomationFolderMenu(node: node, folders: folders, place: place, deeds: deeds)
    }
}

/// Move to Folder: the folders there are, none, or a new one.
struct AutomationFolderMenu: View {
    let node: AutomationNode
    let folders: [String]
    let place: AutomationsPlace
    let deeds: AutomationDeeds
    var title = "Move to Folder"

    var body: some View {
        Menu(title) {
            ForEach(folders, id: \.self) { name in
                Button(name) { deeds.perform(.folder(node.id, name)) }.disabled(name == node.job.folder)
            }
            if !folders.isEmpty { Divider() }
            Button("No Folder") { deeds.perform(.folder(node.id, nil)) }.disabled(node.job.folder == nil)
            Button("New Folder…") { place.newFolderJob = node.id }
        }
    }
}

/// A job's own icon (`automation icon`), else the letters of its kind.
struct AutomationJobGlyph: View {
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
