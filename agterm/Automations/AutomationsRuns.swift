import agtermCore
import AppKit
import SwiftUI

/// The runs of all jobs, newest first.
struct AutomationsRuns: View {
    let snapshot: AutomationSnapshot
    let place: AutomationsPlace
    let deeds: AutomationDeeds
    let now: Date

    var body: some View {
        let lines = AutomationRunLine.lines(snapshot.runs)
        VStack(spacing: 0) {
            columns {
                Color.clear.frame(height: 1)
            } job: { Text("JOB") } when: { Text("STARTED") } took: { Text("TOOK") } trigger: { Text("TRIGGER") } result: { Text("RESULT") } buttons: { Color.clear.frame(height: 1) }
                .font(.system(size: 11, weight: .semibold))
                .opacity(0.6)
                .frame(height: 28)
            PageLine()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(lines) { line in
                        row(line)
                        if case .day(_, _, let all, _) = line, place.openDays.contains(line.id) {
                            ForEach(all.filter { !$0.hasFailed }) { row(.run($0)).opacity(0.85) }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automations-runs")
    }

    private func row(_ line: AutomationRunLine) -> some View {
        let shown = AutomationShownLine(line, now: now)
        let job = switch line {
        case .run(let run): run.job
        case .day(let job, _, _, _): job
        }
        return VStack(spacing: 0) {
            columns {
                AutomationDot(tone: shown.tone)
            } job: {
                Text(job).fontWeight(.medium)
            } when: {
                Text(shown.when).monospacedDigit().opacity(0.85)
            } took: {
                Text(shown.took).monospacedDigit().opacity(0.65)
            } trigger: {
                Text(shown.trigger).opacity(0.65)
            } result: {
                Text(shown.result + (shown.note.map { ": \($0)" } ?? "")).toned(shown.tone)
            } buttons: {
                HStack(spacing: 6) {
                    AutomationLineButtons(line: line, place: place, deeds: deeds)
                    if deeds.center.node(job) != nil { Button("Ask") { deeds.ask(job) }.buttonStyle(AutomationButtonStyle()) }
                }
            }
            .font(.system(size: 12.5))
            .frame(height: 39)
            PageLine().opacity(0.6)
        }
        .accessibilityElement(children: .contain)
    }

    // swiftlint:disable:next function_parameter_count
    private func columns(@ViewBuilder dot: () -> some View, @ViewBuilder job: () -> some View, @ViewBuilder when: () -> some View,
                         @ViewBuilder took: () -> some View, @ViewBuilder trigger: () -> some View, @ViewBuilder result: () -> some View,
                         @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 0) {
            dot().frame(width: 20, alignment: .leading)
            job().frame(width: 184, alignment: .leading)
            when().frame(width: 140, alignment: .leading)
            took().frame(width: 92, alignment: .leading)
            trigger().frame(width: 84, alignment: .leading)
            result().frame(maxWidth: .infinity, alignment: .leading)
            buttons().frame(width: 190, alignment: .trailing)
        }
        .lineLimit(1)
    }
}

/// What a run printed. It grows while the run works.
struct AutomationLogView: View {
    /// A longer log is cut at its beginning; the file has all of it.
    nonisolated static let limit = 512 * 1024

    let run: AutomationRun
    let deeds: AutomationDeeds
    @State private var text: String?
    @State private var isCut = false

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
