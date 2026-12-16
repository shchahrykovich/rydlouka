import agtermCore
import AppKit
import SwiftUI

/// The runs of all jobs by day, newest first. A click shows a run's log.
struct AutomationsRuns: View {
    let snapshot: AutomationSnapshot
    @Bindable var place: AutomationsPlace
    let deeds: AutomationDeeds
    let now: Date

    private struct Section: Identifiable {
        let title: String
        var lines: [AutomationRunLine]
        var id: String { title }
    }

    var body: some View {
        let runs = snapshot.runs.filter { run in
            (!place.onlyFailed || run.hasFailed) && PageSearchField.matches(place.runQuery, in: [run.job, AutomationText.result(run)])
        }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                PageSearchField(prompt: "Filter", query: $place.runQuery, label: "Filter the runs", identifier: "automations-runs-filter")
                Picker("Show", selection: $place.onlyFailed) {
                    Text("All").tag(false)
                    Text("Failed").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("automations-runs-failed")
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections(runs)) { section in
                        Text(section.title).font(.system(size: 12.5, weight: .semibold)).opacity(0.65).accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, 12)
                            .padding(.top, 16)
                            .padding(.bottom, 4)
                        ForEach(section.lines) { line in
                            row(line)
                            if case .day(_, _, let all, _) = line, place.openDays.contains(line.id) {
                                ForEach(all.filter { !$0.hasFailed }) { row(.run($0)).padding(.leading, 56) }
                            }
                        }
                    }
                    if runs.isEmpty { Text(snapshot.runs.isEmpty ? "No runs yet." : "No runs match.").opacity(0.65).padding(12) }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automations-runs")
    }

    /// What runs now, then a part for each day.
    private func sections(_ runs: [AutomationRun]) -> [Section] {
        var sections = [Section(title: "Now", lines: runs.filter { !$0.status.isFinished }.map { .run($0) })]
        for line in AutomationRunLine.lines(runs.filter(\.status.isFinished)) {
            let date = switch line {
            case .run(let run): run.at
            case .day(_, let day, _, _): day
            }
            let title = AutomationText.day(date, now: now)
            if sections.last?.title == title { sections[sections.count - 1].lines.append(line) } else { sections.append(Section(title: title, lines: [line])) }
        }
        return sections.filter { !$0.lines.isEmpty }
    }

    private func row(_ line: AutomationRunLine) -> some View {
        let shown = AutomationShownLine(line, now: now)
        let (job, run): (String, AutomationRun?) = switch line {
        case .run(let run): (run.job, run)
        case .day(let job, _, _, _): (job, nil)
        }
        return Button {
            if let run { place.log = run } else if place.openDays.contains(line.id) { place.openDays.remove(line.id) } else { place.openDays.insert(line.id) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(run.map { AutomationText.clock($0.at) } ?? "").monospacedDigit().opacity(0.65).frame(width: 40, alignment: .leading)
                AutomationDot(tone: shown.tone).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(job).fontWeight(.semibold)
                        Text(shown.result).toned(run == nil ? .plain : shown.tone)
                        if let run, run.trigger != .schedule { Text(shown.trigger).opacity(0.65) }
                        if run == nil { Image(systemName: place.openDays.contains(line.id) ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold)).opacity(0.5) }
                    }
                    .lineLimit(1)
                    if let note = shown.note { Text(note).font(.system(size: 12)).opacity(0.65).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(shown.took).font(.system(size: 12)).monospacedDigit().opacity(0.65)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(AutomationRowStyle())
        .contextMenu {
            if let run {
                Button("Show Log") { place.log = run }
                if deeds.center.node(job) != nil {
                    Button("Open Terminal") { deeds.openTerminal(run.id) }
                    Button("Ask in Chat") { deeds.ask(job) }
                }
            }
        }
        .accessibilityHint(run == nil ? "Lists the runs one by one" : "Shows the log")
    }
}

/// A row that is a button: it darkens while pressed and on hover.
struct AutomationRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { AutomationRow(configuration: configuration) }

    private struct AutomationRow: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background { RoundedRectangle(cornerRadius: 8).opacity(configuration.isPressed ? 0.12 : isHovered ? 0.06 : 0) }
                .onHover { isHovered = $0 }
        }
    }
}

/// The log of one run, over the tabs of Automations.
struct AutomationLogView: View {
    let run: AutomationRun
    let deeds: AutomationDeeds

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { deeds.place.log = nil } label: { Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(AutomationButtonStyle())
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("automations-back")
                VStack(alignment: .leading, spacing: 1) {
                    Text(run.job).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    let shown = AutomationShownLine(.run(run), now: Date())
                    HStack(spacing: 5) {
                        Text(shown.when)
                        Text(shown.result + (shown.note.map { ": \($0)" } ?? "")).toned(shown.tone, faint: 1)
                        if run.status.isFinished { Text(shown.took).opacity(0.8) }
                    }
                    .font(.system(size: 11.5))
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                if let path = run.log {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                }
                if deeds.center.node(run.job) != nil {
                    Button("Open Terminal") { deeds.openTerminal(run.id) }.toolTip(deeds.terminalTip(run.id))
                    Button("Ask in Chat") { deeds.ask(run.job) }
                }
            }
            .buttonStyle(AutomationButtonStyle())
            .padding(.horizontal, 16)
            .frame(height: 52)
            PageLine()
            AutomationLogText(run: run)
        }
    }
}

/// What a run printed. It grows while the run works.
struct AutomationLogText: View {
    /// A longer log is cut at its beginning; the file has all of it.
    nonisolated static let limit = 512 * 1024

    let run: AutomationRun
    @State private var text: String?
    @State private var isCut = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isCut { Text("Only the end of the log. The file has all of it.").font(.system(size: 12)).opacity(0.65).padding(.horizontal, 20).padding(.top, 8) }
            if let text, !text.isEmpty {
                PlainTextView(text: text).accessibilityIdentifier("automations-log")
            } else {
                Text(text == nil ? "" : "Nothing was printed.").opacity(0.5).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: run.status) { await follow() }
    }

    private func follow() async {
        guard let path = run.log else {
            text = ""
            return
        }
        repeat {
            let (new, cut) = await Background.run(.userInitiated) { Self.read(path) }
            if new != text { (text, isCut) = (new, cut) }
            guard !run.status.isFinished else { return }
            try? await Task.sleep(for: .seconds(1))
        } while !Task.isCancelled
    }

    nonisolated static func read(_ path: String) -> (text: String, isCut: Bool) {
        guard let file = FileHandle(forReadingAtPath: path) else { return ("The log is gone: the oldest ones are deleted to save space.", false) }
        defer { try? file.close() }
        let size = Int((try? file.seekToEnd()) ?? 0)
        try? file.seek(toOffset: UInt64(max(0, size - limit)))
        let data = (try? file.read(upToCount: limit)) ?? Data()
        return (AutomationText.plainLog(String(decoding: data, as: UTF8.self)), size > limit)
    }
}

/// Text that can be selected and searched as a whole. It stays at its end while it grows there.
private struct PlainTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.drawsBackground = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textContainerInset = NSSize(width: 14, height: 12)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.textColor = GhosttyApp.shared.terminalThemeIsDark ? NSColor(white: 0.91, alpha: 1) : NSColor(white: 0.12, alpha: 1)
        guard view.string != text else { return }
        let wasAtEnd = view.string.isEmpty || scroll.contentView.bounds.maxY >= view.bounds.maxY - 20
        view.string = text
        if wasAtEnd { view.scrollToEndOfDocument(nil) }
    }
}
