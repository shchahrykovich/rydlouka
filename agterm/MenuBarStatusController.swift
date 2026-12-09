import agtermCore
import AppKit
import Observation

/// The menu bar icon (`InterfaceElement.menuBarIcon`): the Dock menu under a shovel, dotted while
/// `WindowLibrary.anySessionNeedsAttention`.
@MainActor
final class MenuBarStatusController: NSObject, NSMenuDelegate {
    private let library: WindowLibrary
    private let buildMenu: () -> NSMenu
    private(set) var statusItem: NSStatusItem?
    private var trackingGeneration = 0

    init(library: WindowLibrary, buildMenu: @escaping () -> NSMenu) {
        self.library = library
        self.buildMenu = buildMenu
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: .agtermAppearanceChanged, object: nil)
        apply(shown: !GhosttyApp.shared.hiddenInterfaceElements.contains(.menuBarIcon))
        trackAttention()
    }

    func apply(shown: Bool) {
        if shown, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.delegate = self
            item.menu = menu
            item.button?.toolTip = AppIdentity.displayName
            item.button?.setAccessibilityLabel(AppIdentity.displayName)
            item.button?.setAccessibilityIdentifier("menu-bar-icon")
            statusItem = item
            updateImage()
        } else if !shown, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // rebuilt on every open, as the Dock asks for its menu, so recent and attention lists are current
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let fresh = buildMenu()
        for item in fresh.items {
            fresh.removeItem(item)
            menu.addItem(item)
        }
    }

    @objc private func settingsChanged() {
        apply(shown: !GhosttyApp.shared.hiddenInterfaceElements.contains(.menuBarIcon))
    }

    private func trackAttention() {
        updateImage()
        trackingGeneration += 1
        let generation = trackingGeneration
        withObservationTracking {
            _ = library.anySessionNeedsAttention
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.trackingGeneration == generation else { return }
                    self.trackAttention()
                }
            }
        }
    }

    private func updateImage() {
        statusItem?.button?.image = library.anySessionNeedsAttention ? Self.dottedIcon : Self.plainIcon
    }

    static let plainIcon = shovel(dotted: false)
    static let dottedIcon = shovel(dotted: true)

    /// A one-color template shovel, grip top-right, so the menu bar tints it for light and dark.
    private static func shovel(dotted: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSGraphicsContext.current?.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: 9, yBy: 9)
            transform.rotate(byDegrees: -45)
            transform.concat()
            NSColor.black.set()
            let grip = NSBezierPath(roundedRect: NSRect(x: -2.2, y: 5.6, width: 4.4, height: 3.6), xRadius: 1.4, yRadius: 1.4)
            grip.lineWidth = 1.4
            grip.stroke()
            NSBezierPath(rect: NSRect(x: -0.75, y: -2, width: 1.5, height: 7.7)).fill()
            let blade = NSBezierPath()
            blade.move(to: NSPoint(x: -3.6, y: -2.6))
            blade.line(to: NSPoint(x: 3.6, y: -2.6))
            blade.line(to: NSPoint(x: 3.6, y: -6))
            blade.curve(to: NSPoint(x: 0, y: -9.8), controlPoint1: NSPoint(x: 3.6, y: -8.2), controlPoint2: NSPoint(x: 1.6, y: -9.2))
            blade.curve(to: NSPoint(x: -3.6, y: -6), controlPoint1: NSPoint(x: -1.6, y: -9.2), controlPoint2: NSPoint(x: -3.6, y: -8.2))
            blade.close()
            blade.fill()
            NSGraphicsContext.current?.restoreGraphicsState()
            #if DEBUG
            // a dev build's shovel sits in a frame, as its Dock icon has a border, so it is never mistaken for the deployed app
            let frame = NSBezierPath(roundedRect: NSRect(x: 0.6, y: 0.6, width: 16.8, height: 16.8), xRadius: 4, yRadius: 4)
            frame.lineWidth = 1.2
            frame.stroke()
            #endif
            if dotted {
                NSBezierPath(ovalIn: NSRect(x: 12.4, y: 0.6, width: 5, height: 5)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppIdentity.displayName
        return image
    }
}
