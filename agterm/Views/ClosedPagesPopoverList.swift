import SwiftUI
import agtermCore

/// ClosedPagesPopoverList is the clock popover's list of closed pages under its sessions: `visibleRows` rows tall,
/// the rest reached by scrolling, so a long history never pushes the sessions out of the popover.
struct ClosedPagesPopoverList: View {
    let pages: [ClosedPage]
    let foreground: Color
    let hoverColor: Color
    let onSelect: (UUID) -> Void
    @State private var rowHeight: CGFloat = 0

    static let visibleRows = 2
    private static let spacing: CGFloat = 2

    var body: some View {
        ScrollView {
            VStack(spacing: Self.spacing) {
                ForEach(pages) { page in
                    SessionPopoverRow(title: page.title, subtitle: page.subtitle ?? "", remote: page.host != nil,
                                      status: nil, statusColorHex: nil, statusShape: nil, foreground: foreground,
                                      hoverColor: hoverColor, accessibilityID: "closed-page-row") { onSelect(page.id) }
                        .background(GeometryReader { row in
                            Color.clear.preference(key: ClosedPageRowHeightKey.self, value: row.size.height)
                        })
                }
            }
        }
        .frame(height: height)
        .scrollBounceBehavior(.basedOnSize)
        .onPreferenceChange(ClosedPageRowHeightKey.self) { rowHeight = $0 }
    }

    private var height: CGFloat {
        let rows = CGFloat(min(pages.count, Self.visibleRows))
        let row = rowHeight > 0 ? rowHeight : CGFloat(GhosttyApp.shared.interfaceMetrics.scaled(40))
        return row * rows + Self.spacing * max(0, rows - 1)
    }
}

private struct ClosedPageRowHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
