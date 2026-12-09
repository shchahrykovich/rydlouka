import ClaudeUsage
import SwiftUI

/// Usage: what Claude Code sessions cost, which tools they spent it on, and how much of the limits is left.
struct UsagePage: View {
    let model: ClaudeUsageModel
    @Bindable var navigation: UsageNavigation
    let actions: AppActions

    var body: some View {
        Group {
            if let session = navigation.session, navigation.tab == .sessions {
                UsageSessionPage(session: model.session(session.id) ?? session, model: model, navigation: navigation, actions: actions)
                    .id(session.id)
            } else {
                VStack(spacing: 0) {
                    header
                    PageLine()
                    content
                }
            }
        }
        .font(.system(size: 14))
        .onChange(of: navigation.tab) { navigation.tool = nil }
    }

    private var header: some View {
        HStack(spacing: 0) {
            UsageTabs(selection: $navigation.tab)
            Spacer(minLength: 4)
            if navigation.tab != .limits {
                UsagePicker(name: "Period", choices: UsagePeriod.allCases.map { ($0, $0.title) }, selection: $navigation.period)
                    .fixedSize()
                    .accessibilityIdentifier("usage-period")
            }
            if offered.count > 1 {
                UsagePicker(name: "Claude configuration", choices: offered.map { (Optional($0.id), $0.name) } + [(nil, "All configurations")],
                            selection: Binding { configuration } set: { navigation.configuration = $0 })
                    .accessibilityIdentifier("usage-configuration")
            }
        }
        .padding(.leading, 32)
        .padding(.trailing, 16)
        .frame(height: 52)
    }

    /// Limits exist for each configuration; the other tabs show only the ones whose sessions are counted.
    private var offered: [ClaudeConfiguration] { navigation.tab == .limits ? model.configurations.all : model.counted }

    /// The chosen configuration, or all of them when it is not offered here.
    private var configuration: String? {
        if offered.count == 1 { return offered[0].id }
        return offered.contains { $0.id == navigation.configuration } ? navigation.configuration : nil
    }

    @ViewBuilder private var content: some View {
        if let problem = model.problem {
            UsageNotice(text: problem)
        } else if !model.isLoaded {
            UsageNotice(text: "Reading your Claude sessions…", isWorking: true)
        } else if offered.isEmpty {
            UsageNotice(text: "No configuration counts its sessions here. Turn it on in Settings › Claude.")
        } else {
            switch navigation.tab {
            case .sessions:
                UsageSessionsView(model: model, navigation: navigation, configuration: configuration)
            case .tools:
                UsageToolsView(model: model, navigation: navigation, configuration: configuration)
            case .limits:
                UsageLimitsView(model: model, configurations: configuration.flatMap { model.configurations[$0] }.map { [$0] } ?? offered)
            }
        }
    }
}
