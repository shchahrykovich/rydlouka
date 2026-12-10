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
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        VStack(spacing: 2) {
            ForEach(WindowView.menuViews, id: \.self) { view in
                // a channel has its own row in the workspace
                let selected = store.windowView == view && (view != .chat || store.shownChat == .common)
                let unread = view == .chat ? unreadInCommonChat : 0
                let notice = view == .router ? router?.notice?.summary : nil
                let text = selected ? Color(nsColor: SidebarCellView.themeTextColor(selected: true)) : chromeText
                Button {
                    store.setWindowView(view)
                } label: {
                    row(symbol: view.symbolName, title: view.displayName, foreground: text, needsAction: notice != nil, unread: unread)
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
                .accessibilityValue([selected ? "selected" : nil, notice, unread > 0 ? "\(unread) new" : nil].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("sidebar-menu-\(view.rawValue)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func row(symbol: String, title: String, foreground: Color, needsAction: Bool = false, unread: Int = 0) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 18)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 0)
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
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule().fill(Color.accentColor))
    }
}

/// Says that a view needs the user.
private struct ActionNeededMark: View {
    var body: some View {
        Text("!")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.black.opacity(0.85))
            .frame(width: 16, height: 16)
            .background(Circle().fill(RouterColor.attention))
    }
}
