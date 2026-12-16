import agtermCore
import RouterServer
import SwiftUI

/// The block at the top of the sidebar (`InterfaceElement.sidebarMenu`): one row per `WindowView.menuViews`
/// entry, highlighted like a session while it is shown.
struct SidebarMenu: View {
    let store: AppStore
    let chromeText: Color
    let fontSize: CGFloat
    let tipsShown: Bool
    let router: Router?
    let unreadInCommonChat: Int
    let commonChatStatus: AgentStatus
    let automations: AutomationCenter?
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        VStack(spacing: 2) {
            ForEach(WindowView.menuViews, id: \.self) { view in
                // a channel has its own row in the workspace
                let selected = store.windowView == view && (view != .chat || store.shownChat == .common)
                let unread = view == .chat ? unreadInCommonChat : 0
                let running = view == .automations ? automations?.runningCount ?? 0 : 0
                let notice = notice(of: view)
                let isWriting = view == .chat && commonChatStatus == .active
                // a view with nothing new steps back behind the sessions
                let text = selected ? Color(nsColor: SidebarCellView.themeTextColor(selected: true))
                    : unread > 0 || notice != nil || isWriting ? chromeText : Color(nsColor: SidebarCellView.dimmed(NSColor(chromeText), to: 0.72))
                Button {
                    store.setWindowView(view)
                } label: {
                    row(symbol: view.symbolName, title: view.displayName, foreground: text, needsAction: notice != nil, unread: unread, running: running,
                        isWriting: isWriting)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: SidebarRowView.pillRadius)
                                    .fill(Color(nsColor: SidebarRowView.pillColor(inKeyWindow: activeState == .key)))
                            }
                        }
                }
                .buttonStyle(.plain)
                .toolTip(notice ?? "", isShown: tipsShown && notice != nil)
                .accessibilityLabel(view.displayName)
                .accessibilityValue([selected ? "selected" : nil, notice, unread > 0 ? "\(unread) new" : nil,
                                     isWriting ? "an answer is being written" : nil, running > 0 ? "\(running) running" : nil].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("sidebar-menu-\(view.rawValue)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    /// Why a view needs the user, for the tooltip of its mark.
    private func notice(of view: WindowView) -> String? {
        switch view {
        case .chat: commonChatStatus == .blocked ? "Action needed: the chat waits for you" : nil
        case .router: router?.notice?.summary
        case .automations:
            automations?.snapshot.map { $0.jobsNeedUser ? "Action needed: a job waits for you" : $0.secretsNeedUser ? "Action needed: a secret has no value" : nil } ?? nil
        default: nil
        }
    }

    private func row(symbol: String, title: String, foreground: Color, needsAction: Bool, unread: Int = 0, running: Int = 0,
                     isWriting: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 18)
            Text(title)
                .fontWeight(unread > 0 ? .semibold : nil)
                .lineLimit(1)
            Spacer(minLength: 0)
            if running > 0 { Text("\(running)").font(.system(size: 11, weight: .medium)).monospacedDigit().opacity(0.7) }
            // the ring of `StatusIconView`
            if isWriting { Image(systemName: "circle").font(.system(size: 8, weight: .bold)).opacity(0.5).frame(width: 16) }
            if needsAction { ActionNeededMark() }
            if unread > 0 { UnreadMark(count: unread) }
        }
        .font(.system(size: fontSize))
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .frame(height: fontSize + 15)
        .contentShape(Rectangle())
    }
}

private struct UnreadMark: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color(nsColor: MarkColor.count))
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule().fill(Color(nsColor: MarkColor.messages)))
    }
}

/// Says that a view needs the user.
struct ActionNeededMark: View {
    var body: some View {
        Text("!")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.black.opacity(0.85))
            .frame(width: 16, height: 16)
            .background(Circle().fill(RouterColor.attention))
    }
}
