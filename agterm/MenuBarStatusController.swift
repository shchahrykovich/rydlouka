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

    /// A one-color template spade, handle top-right, so the menu bar tints it for light and dark.
    /// Drawn y-down in the Dock artwork's 100-unit space, so both share one outline.
    private static func shovel(dotted: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSGraphicsContext.current?.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: 9, yBy: 9)
            transform.rotate(byDegrees: 40)
            transform.scale(by: 0.1764)
            transform.translateX(by: -50, yBy: -50)
            transform.concat()
            NSColor.black.set()
            NSBezierPath(roundedRect: NSRect(x: 45, y: 4, width: 10, height: 54), xRadius: 3, yRadius: 3).fill()
            let blade = NSBezierPath()
            blade.move(to: NSPoint(x: 30, y: 56))
            blade.line(to: NSPoint(x: 70, y: 56))
            blade.line(to: NSPoint(x: 70, y: 70))
            blade.curve(to: NSPoint(x: 50, y: 96), controlPoint1: NSPoint(x: 70, y: 81), controlPoint2: NSPoint(x: 60, y: 89))
            blade.curve(to: NSPoint(x: 30, y: 70), controlPoint1: NSPoint(x: 40, y: 89), controlPoint2: NSPoint(x: 30, y: 81))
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
                NSBezierPath(ovalIn: NSRect(x: 12.4, y: 12.4, width: 5, height: 5)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppIdentity.displayName
        return image
    }
}
