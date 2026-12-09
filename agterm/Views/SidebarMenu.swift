import agtermCore
import SwiftUI

/// The block at the top of the sidebar (`InterfaceElement.sidebarMenu`): a Search row that opens the Go to
/// Session palette, then one row per `WindowView.menuViews` entry, highlighted while it is shown.
struct SidebarMenu: View {
    let store: AppStore
    let chromeText: Color
    let fontSize: CGFloat
    let searchHelp: String
    let tipsShown: Bool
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
                Button {
                    store.setWindowView(view)
                } label: {
                    row(symbol: view.symbolName, title: view.displayName, foreground: chromeText)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? chromeText.opacity(0.12) : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(view.displayName)
                .accessibilityValue(selected ? "selected" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("sidebar-menu-\(view.rawValue)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func row(symbol: String, title: String, foreground: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 18)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: fontSize))
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .frame(height: fontSize + 15)
        .contentShape(Rectangle())
    }
}
