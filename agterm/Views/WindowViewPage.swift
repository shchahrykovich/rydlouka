import AppKit
import agtermCore
import SwiftUI

/// A sidebar menu view drawn over the terminal area, opaque so nothing of the deck shows through. It holds
/// keyboard focus while shown, so typing never reaches the session behind it; Esc returns to the terminal.
/// `keyboardFree` is false while a palette or picker owns the keyboard, and focus comes back when it ends.
struct WindowViewPage<Content: View>: View {
    let view: WindowView
    let chromeText: Color
    let terminalColor: Color
    let keyboardFree: Bool
    let onClose: () -> Void
    @ViewBuilder let content: Content
    @FocusState private var focused: Bool

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // a scroll view at the top edge draws its content under the title bar
            .clipped()
            .foregroundStyle(chromeText)
            // a color spreads into the safe area by default, over the line under the title bar;
            // the tint sets a page apart from the sidebar, which shows the bare terminal color
            .background(chromeText.opacity(0.05), ignoresSafeAreaEdges: [])
            .background(terminalColor, ignoresSafeAreaEdges: [])
            .terminalColorScheme()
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

extension View {
    /// Draws system controls for the terminal theme. The theme can be dark while macOS is light, and a placeholder,
    /// a spinner or a disabled button would then be dark on dark.
    func terminalColorScheme() -> some View {
        environment(\.colorScheme, GhosttyApp.shared.terminalThemeIsDark ? .dark : .light)
    }

    /// A sheet of a page inherits the page's colors, so its window takes the terminal theme too; it follows macOS otherwise.
    func terminalSheetWindow() -> some View {
        background(TerminalSheetWindow(dark: GhosttyApp.shared.terminalThemeIsDark))
    }
}

private struct TerminalSheetWindow: NSViewRepresentable {
    let dark: Bool

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.dark = dark
        view.apply()
    }

    final class Probe: NSView {
        var dark = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() { window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
    }
}

/// A view with nothing in it yet.
struct EmptyWindowView: View {
    let view: WindowView

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(view.displayName)
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 24)
                .frame(height: 52)
                .accessibilityAddTraits(.isHeader)
            PageLine()
            Text("Nothing here yet")
                .opacity(0.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The line under the header of a window view.
struct PageLine: View {
    var body: some View {
        Rectangle().opacity(0.1).frame(height: 1)
    }
}
