import AppKit
import SwiftUI

extension View {
    /// Shows `card` above the view while the pointer rests on it. The card is a window of its own that takes no
    /// clicks and no keys, so the terminal under it keeps the keyboard.
    func hoverCard<Card: View>(isShown: Bool = true, @ViewBuilder _ card: () -> Card) -> some View {
        background(HoverCardAnchor(card: isShown ? AnyView(card()) : nil).accessibilityHidden(true))
    }
}

private struct HoverCardAnchor: NSViewRepresentable {
    let card: AnyView?

    func makeNSView(context _: Context) -> HoverCardView { HoverCardView() }

    func updateNSView(_ view: HoverCardView, context _: Context) { view.card = card }

    static func dismantleNSView(_ view: HoverCardView, coordinator _: ()) { view.hide() }
}

/// Tracks the pointer over the area it backs and owns the card's window.
final class HoverCardView: NSView {
    static let delay: TimeInterval = 0.3

    var card: AnyView? {
        didSet {
            if let card { hosting?.rootView = card } else { hide() }
        }
    }

    private var hosting: NSHostingView<AnyView>?
    private var panel: NSPanel?
    private var waiting: DispatchWorkItem?
    private var isInside = false

    var isCardShown: Bool { panel != nil }

    /// Never a click target, so the control in front keeps its clicks.
    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with _: NSEvent) {
        isInside = true
        let show = DispatchWorkItem { [weak self] in self?.show() }
        waiting = show
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay, execute: show)
    }

    override func mouseExited(with _: NSEvent) { hide() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow !== window else { return }
        hide()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        // the tracking area is off in a window without the keyboard, so no exit would close the card
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(windowLostKey), name: NSWindow.didResignKeyNotification, object: newWindow)
        }
    }

    @objc private func windowLostKey(_: Notification) { hide() }

    func show() {
        guard isInside, panel == nil, let card, let window else { return }
        let hosting = NSHostingView(rootView: card)
        let size = hosting.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.appearance = NSAppearance(named: GhosttyApp.shared.terminalThemeIsDark ? .darkAqua : .aqua)
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        let place = window.convertToScreen(convert(bounds, to: nil))
        var origin = NSPoint(x: place.minX, y: place.maxY + 6)
        if let screen = window.screen?.visibleFrame { origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width) }
        panel.setFrameOrigin(origin)
        // a child window moves with its parent and goes away when the parent is ordered out
        window.addChildWindow(panel, ordered: .above)
        self.hosting = hosting
        self.panel = panel
    }

    func hide() {
        isInside = false
        waiting?.cancel()
        waiting = nil
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.close()
        self.panel = nil
        hosting = nil
    }
}
