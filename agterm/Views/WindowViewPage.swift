import agtermCore
import SwiftUI

/// A sidebar menu view drawn over the terminal area, opaque so nothing of the deck shows through. It holds
/// keyboard focus while shown, so typing never reaches the session behind it; Esc returns to the terminal.
/// `keyboardFree` is false while a palette or picker owns the keyboard, and focus comes back when it ends.
struct WindowViewPage: View {
    let view: WindowView
    let chromeText: Color
    let terminalColor: Color
    let keyboardFree: Bool
    let onClose: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(view.displayName)
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 24)
                .frame(height: 52)
                .accessibilityAddTraits(.isHeader)
            Rectangle()
                .fill(chromeText.opacity(0.1))
                .frame(height: 1)
            Text("Nothing here yet")
                .foregroundStyle(chromeText.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(chromeText)
        .background(terminalColor)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
        .onAppear { focused = keyboardFree }
        .onChange(of: keyboardFree) { _, free in
            if free { focused = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("window-view-\(view.rawValue)")
    }
}
