import agtermCore
import RouterServer
import SwiftUI

/// The block at the top of the sidebar (`InterfaceElement.sidebarMenu`): a Search row that opens the Go to
/// Session palette, then one row per `WindowView.menuViews` entry, highlighted while it is shown.
struct SidebarMenu: View {
    let store: AppStore
    let chromeText: Color
    let fontSize: CGFloat
    let searchHelp: String
    let tipsShown: Bool
    let router: Router?
    let onSearch: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            Button(action: onSearch) {
                row(symbol: "magnifyingglass", title: "Search", foreground: chromeText.opacity(0.6))
                    .background(RoundedRectangle(cornerRadius: 6).fill(chromeText.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 4)
            .toolTip(searchHelp, isShown: tipsShown)
            .accessibilityLabel("Search")
            .accessibilityIdentifier("sidebar-menu-search")

            ForEach(WindowView.menuViews, id: \.self) { view in
                let selected = store.windowView == view
                let notice = view == .router ? router?.notice?.summary : nil
                Button {
                    store.setWindowView(view)
                } label: {
                    row(symbol: view.symbolName, title: view.displayName, foreground: chromeText, needsAction: notice != nil)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? chromeText.opacity(0.12) : .clear))
                }
                .buttonStyle(.plain)
                .toolTip(notice ?? "", isShown: tipsShown && notice != nil)
                .accessibilityLabel(view.displayName)
                .accessibilityValue([selected ? "selected" : nil, notice].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("sidebar-menu-\(view.rawValue)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func row(symbol: String, title: String, foreground: Color, needsAction: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 18)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 0)
            if needsAction { ActionNeededMark() }
        }
        .font(.system(size: fontSize))
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .frame(height: fontSize + 15)
        .contentShape(Rectangle())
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
