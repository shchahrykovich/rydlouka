import agtermCore
import AppKit

/// The buttons a workspace or folder row shows while the pointer is over it. Zero wide otherwise, so the name takes the space.
final class RowButtonStrip: NSView {
    final class Button: NSButton {
        let button: RowButton
        init(_ button: RowButton) {
            self.button = button
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

        /// NSButton acts on a Control-click, so that click goes up to `SidebarOutlineView.mouseDown`, which opens the
        /// row menu as a right-click does.
        override func mouseDown(with event: NSEvent) {
            guard event.modifierFlags.contains(.control) else { return super.mouseDown(with: event) }
            nextResponder?.mouseDown(with: event)
        }
    }

    /// What one button looks like now; a changed one is built again.
    struct Look: Equatable {
        let button: RowButton
        let title: String
        let identifier: String
        let image: NSImage?
        let isEnabled: Bool
    }

    private static let side: CGFloat = 16
    private static let gap: CGFloat = 4

    private(set) var buttons: [Button] = []
    private var looks: [Look] = []
    private lazy var width = widthAnchor.constraint(equalToConstant: 0)
    var color: NSColor? {
        didSet { buttons.forEach { $0.contentTintColor = color } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        clipsToBounds = true
        // in a sidebar too narrow for all of them the strip gets less, and its first buttons are cut off
        width.priority = .init(999)
        width.isActive = true
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: [Look], target: AnyObject, action: Selector) {
        let changed = next != looks
        if changed {
            looks = next
            buttons.forEach { $0.removeFromSuperview() }
            buttons = next.map { look in
                let button = Button(look.button)
                button.isBordered = false
                button.image = look.image
                button.imagePosition = .imageOnly
                button.imageScaling = .scaleProportionallyDown
                button.contentTintColor = color
                button.isEnabled = look.isEnabled
                button.setAccessibilityIdentifier(look.identifier)
                button.setAccessibilityLabel(look.title)
                button.toolTip = look.title
                button.target = target
                button.action = action
                addSubview(button)
                return button
            }
        }
        // the outline's layout asks again for a row under the pointer, so only a change may ask for another pass
        guard changed || isHidden != next.isEmpty else { return }
        isHidden = next.isEmpty
        // the last one ends at the row's status icon, which has its own space
        width.constant = next.isEmpty ? 0 : CGFloat(next.count) * (Self.side + Self.gap) - Self.gap
        needsLayout = true
    }

    func hide() {
        isHidden = true
        width.constant = 0
    }

    func contains(_ point: NSPoint) -> Bool {
        !isHidden && bounds.contains(convert(point, from: nil)) && buttons.contains { $0.bounds.contains($0.convert(point, from: nil)) }
    }

    override func layout() {
        super.layout()
        let start = bounds.width - width.constant
        for (index, button) in buttons.enumerated() {
            let isLast = index == buttons.count - 1
            button.frame = NSRect(x: start + CGFloat(index) * (Self.side + Self.gap), y: 0, width: Self.side + (isLast ? 0 : Self.gap), height: Self.side)
        }
    }
}
