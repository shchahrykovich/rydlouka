import agtermCore
import SwiftUI

extension WindowContentView {
    /// The full-width bar under the sidebar and the terminals (`InterfaceElement.statusBar`). Transparent like
    /// the sidebar footer, so the window's terminal color shows through.
    @ViewBuilder var statusBar: some View {
        if shows(.statusBar) {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(chromeText.opacity(0.1))
                    .frame(height: 1)
                HStack(spacing: 12) {
                    if let usage = actions.claudeUsage {
                        ClaudeLimitsBar(model: usage, showsHints: !chromeCovered) { configuration in
                            usageNavigation.showLimits(of: configuration.id)
                            store.setWindowView(.usage)
                        }
                    }
                    ForEach(StatusBarItem.items(at: .leading), id: \.self, content: statusBarItem)
                    Spacer(minLength: 0)
                    ForEach(StatusBarItem.items(at: .trailing), id: \.self, content: statusBarItem)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
            }
            .font(.system(size: 11))
            .foregroundStyle(chromeText.opacity(0.75))
            .terminalColorScheme()
            .accessibilityIdentifier("status-bar")
        }
    }

    @ViewBuilder private func statusBarItem(_ item: StatusBarItem) -> some View {
        switch item {
        case .sessionCount:
            let count = store.workspaces.reduce(0) { $0 + $1.sessions.count }
            HStack(spacing: 4) {
                Image(systemName: item.symbolName)
                Text("\(count)").monospacedDigit()
            }
            .toolTip(item.help, isShown: !chromeCovered)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(StatusBarItem.sessionCountLabel(count))
            .accessibilityIdentifier("status-bar-\(item.rawValue)")
        }
    }
}
