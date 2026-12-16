import agtermCore
import AppKit
import ServiceManagement
import SwiftUI

/// The place in one window's Automations.
@MainActor
@Observable
final class AutomationsPlace {
    enum Tab: String, CaseIterable { case calendar = "Calendar", jobs = "Jobs", runs = "Runs", secrets = "Secrets" }
    enum Span: String, CaseIterable { case day = "Day", week = "Week" }

    /// The name of a secret that gets a value.
    struct SecretEntry: Identifiable {
        let name: String
        var description = ""
        let isNew: Bool
        var id: String { name }
    }

    var tab = Tab.calendar
    var span = Span.week
    /// A time in the shown day or week.
    var date = Date()
    /// The only job in the calendar; nil shows all.
    var only: String?
    /// The chosen block, by the id of its mark.
    var mark: String?
    var job: String?
    var jobQuery = ""
    /// The folders of the list of jobs that show only their name.
    var closedFolders: Set<String> = []
    /// The job that goes into a folder the user is naming.
    var newFolderJob: String?
    var runQuery = ""
    var onlyFailed = false
    /// The days whose runs are listed one by one.
    var openDays: Set<String> = []
    /// The run whose log is shown, over the tabs.
    var log: AutomationRun?
    var secret: SecretEntry?

    func show(_ job: String?) {
        (tab, self.job, jobQuery, log) = (.jobs, job, "", nil)
    }

    /// False when there is no step to go back.
    func goBack() -> Bool {
        guard log != nil else { return false }
        log = nil
        return true
    }
}

/// Automations: what ran, runs and will run on a timer. Jobs are made and changed in the chat, so nothing here edits one.
struct AutomationsPage: View {
    let center: AutomationCenter
    @Bindable var place: AutomationsPlace
    let store: AppStore
    let actions: AppActions
    @State private var newFolder = ""

    var body: some View {
        let deeds = AutomationDeeds(center: center, place: place, store: store, actions: actions)
        Group {
            if let log = place.log {
                AutomationLogView(run: center.snapshot?.runs.first { $0.id == log.id } ?? log, deeds: deeds)
            } else {
                // the line of now moves, and so do "running for" and "next"
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    VStack(alignment: .leading, spacing: 0) {
                        header(now: context.date, deeds: deeds)
                        content(now: context.date, deeds: deeds)
                    }
                }
            }
        }
        .font(.system(size: 13))
        .sheet(item: $place.secret) { AutomationSecretSheet(entry: $0, center: center).terminalSheetWindow() }
        .alert("New Folder", isPresented: Binding { place.newFolderJob != nil } set: { if !$0 { place.newFolderJob = nil } }) {
            // the system draws the alert in its own appearance, not the terminal theme the page's text color follows
            TextField("Name", text: $newFolder).foregroundStyle(Color(nsColor: .textColor))
            Button("Move") {
                if let job = place.newFolderJob, let name = try? AutomationJob.checked(folder: newFolder) { deeds.perform(.folder(job, name)) }
                newFolder = ""
            }
            Button("Cancel", role: .cancel) { newFolder = "" }
        } message: {
            Text("A folder of this list; \(place.newFolderJob ?? "the job") moves into it.")
        }
    }

    @ViewBuilder private func header(now: Date, deeds: AutomationDeeds) -> some View {
        let status = center.snapshot?.status
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Automations").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(status.map { AutomationText.summary($0, now: now) } ?? "Jobs on a timer").font(.system(size: 11.5)).opacity(0.65).lineLimit(1)
                    .accessibilityIdentifier("automations-summary")
            }
            Spacer(minLength: 8)
            if let status, status.jobs > 0 {
                Button { deeds.perform(.set(paused: !status.paused, maxConcurrent: nil, logBudget: nil)) } label: {
                    Label(status.paused ? "Resume All" : "Pause All", systemImage: status.paused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(AutomationButtonStyle(kind: status.paused ? .primary : .plain))
                .toolTip(status.paused ? "Start the schedules of all jobs again" : "No job starts by itself until you resume")
                .accessibilityIdentifier("automations-pause")
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 16)
        .frame(height: 52)
    }

    @ViewBuilder private func content(now: Date, deeds: AutomationDeeds) -> some View {
        AutomationsProblem(center: center)
        if let snapshot = center.snapshot, !snapshot.jobs.isEmpty || !snapshot.runs.isEmpty {
            UsageTabs(selection: $place.tab, spacing: 18, height: 34, page: "automations") { tab in
                switch tab {
                case .jobs: snapshot.jobs.count
                case .secrets: snapshot.secrets.count
                case .calendar, .runs: nil
                }
            } needsAction: { tab in
                tab == .jobs ? snapshot.jobsNeedUser : tab == .secrets && snapshot.secretsNeedUser
            }
            .padding(.horizontal, 24)
            PageLine()
            switch place.tab {
            case .calendar: AutomationsCalendar(snapshot: snapshot, place: place, deeds: deeds, now: now)
            case .jobs: AutomationsJobs(snapshot: snapshot, place: place, deeds: deeds, now: now)
            case .runs: AutomationsRuns(snapshot: snapshot, place: place, deeds: deeds, now: now)
            case .secrets: AutomationsSecrets(snapshot: snapshot, place: place)
            }
        } else {
            PageLine()
            if center.state == .starting { UsageNotice(text: "Starting the automations…", isWorking: true) } else { AutomationsEmpty(deeds: deeds) }
        }
    }
}

/// Why the automations do not work, over whichever page shows them.
struct AutomationsProblem: View {
    let center: AutomationCenter

    var body: some View {
        if case .failed(let why) = center.state {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(RouterColor.attention)
                Text(why + ".").fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 0)
                if center.needsApproval {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(AutomationButtonStyle(kind: .attention))
                }
            }
            .attentionBox()
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .accessibilityIdentifier("automations-problem")
        }
    }
}

private struct AutomationsEmpty: View {
    let deeds: AutomationDeeds
    private static let requests = ["Every Wednesday at 9, check the dependencies of my project", "Every 5 minutes, run scripts/update-data.sh",
                                   "Tomorrow at 10, run the release script"]

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: WindowView.automations.symbolName).font(.system(size: 30, weight: .light)).opacity(0.5).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("No automations yet").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text("An automation runs a command, Claude or Codex on a timer, also while Rydlouka is closed.").opacity(0.7)
            }
            VStack(spacing: 8) {
                ForEach(Self.requests, id: \.self) { request in
                    Button { deeds.write(request) } label: {
                        HStack(spacing: 10) {
                            Text("Ask Rydlouka").opacity(0.65).frame(width: 92, alignment: .leading)
                            Text("“\(request)”").frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.right").font(.system(size: 11)).opacity(0.6)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background { RoundedRectangle(cornerRadius: 8).opacity(0.05) }
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(lineWidth: 1).opacity(0.1) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Writes it in the chat")
                }
            }
            .frame(maxWidth: 560)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automations-empty")
    }
}

/// What the buttons of the page do.
@MainActor
struct AutomationDeeds {
    let center: AutomationCenter
    let place: AutomationsPlace
    let store: AppStore
    let actions: AppActions

    func perform(_ command: AutomationCommand) {
        Task {
            let response = await center.perform(command)
            if !response.ok { fail(AutomationError(response.error ?? "no answer")) }
        }
    }

    func ask(_ job: String) { actions.ask(automation: job, in: store) }

    /// Puts a request in the common chat, for the user to finish and send.
    func write(_ text: String) {
        actions.chatCenter?.drafts[ChatChannel.commonNumber] = text
        store.showChat(.common)
    }

    /// What Open Terminal does for this run or job, in its tooltip.
    func terminalTip(_ target: String) -> String {
        guard let run = try? center.terminal(target).run else { return "Open a terminal in the folder of the job" }
        return run.status.isFinished ? "Go on with the conversation of this run" : "See the agent at work, and type to it"
    }

    /// `target` is a run or a job.
    func openTerminal(_ target: String) {
        do { try actions.openTerminal(target) } catch { fail(error) }
    }

    func allow(_ job: AutomationJob) {
        Task { if let why = await actions.allow(job) { fail(AutomationError(why)) } }
    }

    private func fail(_ error: any Error) { actions.showChatFailure(error, in: NSApp.keyWindow) }
}

// MARK: - Parts

enum AutomationColor {
    static let good = RouterColor.online
    static let failed = Color(red: 1, green: 0.42, blue: 0.42)
    static let running = Color(red: 0.36, green: 0.61, blue: 1)
    static let button = Color(red: 0.04, green: 0.52, blue: 1)

    static func tone(_ tone: AutomationText.Tone) -> Color? {
        switch tone {
        case .plain: nil
        case .good: good
        case .running: running
        case .failed: failed
        case .attention: RouterColor.attention
        }
    }

    static func state(_ state: AutomationMark.State) -> Color? {
        switch state {
        case .ok: good
        case .failed: failed
        case .running: running
        case .planned: nil
        }
    }
}

extension Text {
    /// In the color of what it says, else a little fainter than the rest.
    @MainActor func toned(_ tone: AutomationText.Tone, faint: Double = 0.65) -> some View {
        let color = AutomationColor.tone(tone)
        return foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground)).opacity(color == nil ? faint : 1)
    }
}

extension View {
    func attentionBox() -> some View {
        font(.system(size: 12.5))
            .padding(.vertical, 8)
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .background { RoundedRectangle(cornerRadius: 8).fill(RouterColor.attention.opacity(0.12)) }
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(RouterColor.attention.opacity(0.35)) }
            .accessibilityElement(children: .contain)
    }
}

/// The small buttons of the page, in the color of the theme's text.
struct AutomationButtonStyle: ButtonStyle {
    enum Kind { case plain, primary, attention }
    var kind = Kind.plain
    var isWide = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .font(.system(size: 12, weight: kind == .plain ? .regular : .medium))
            .lineLimit(1)
            .foregroundStyle(kind == .plain ? AnyShapeStyle(.foreground) : AnyShapeStyle(kind == .primary ? .white : Color.black.opacity(0.85)))
            .padding(.horizontal, 9)
            .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
            .frame(height: isWide ? 28 : 24)
            .background {
                switch kind {
                case .plain: RoundedRectangle(cornerRadius: 6).opacity(configuration.isPressed ? 0.2 : 0.1)
                case .primary: RoundedRectangle(cornerRadius: 6).fill(AutomationColor.button.opacity(configuration.isPressed ? 0.8 : 1))
                case .attention: RoundedRectangle(cornerRadius: 6).fill(RouterColor.attention.opacity(configuration.isPressed ? 0.8 : 1))
                }
            }
            .contentShape(Rectangle())
            .fixedSize(horizontal: !isWide, vertical: true)
    }
}

/// `Recent runs`: the heading of a part of a tab.
struct AutomationHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
}

struct AutomationDot: View {
    let tone: AutomationText.Tone

    var body: some View {
        Circle().fill(AutomationColor.tone(tone).map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground))
            .opacity(AutomationColor.tone(tone) == nil ? 0.4 : 1)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}
