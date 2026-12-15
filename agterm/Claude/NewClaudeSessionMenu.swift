import AppKit
import ClaudeUsage
import SwiftUI

/// The Claude items of the sidebar's New Session menu and of File.
struct NewClaudeSessionMenu: View {
    let actions: AppActions
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let model = actions.claudeUsage {
            let list = model.configurations
            Group {
                Button("New Claude Session") { actions.newClaudeSession(list.forNewSession) }
                if list.all.count > 1 {
                    Menu("New Claude Session With") {
                        ForEach(list.all) { configuration in
                            Button(configuration.name) { actions.newClaudeSession(configuration) }
                        }
                    }
                }
            }
            .disabled(!actions.canOpenClaudeSession)
            Button("Claude Settings…") {
                model.opensSettingsTab = true
                openSettings()
            }
        }
    }
}

extension NewClaudeSessionMenu {
    /// The same items for a menu built in AppKit, which cannot host the view above.
    @MainActor
    static func items(actions: AppActions, openSettings: @escaping () -> Void) -> [NSMenuItem] {
        guard let model = actions.claudeUsage else { return [] }
        let list = model.configurations
        let enabled = actions.canOpenClaudeSession
        var items: [NSMenuItem] = [ClosureMenuItem("New Claude Session", enabled: enabled) { actions.newClaudeSession(list.forNewSession) }]
        if list.all.count > 1 {
            let with = NSMenuItem(title: "New Claude Session With", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for configuration in list.all {
                submenu.addItem(ClosureMenuItem(configuration.name, enabled: enabled) { actions.newClaudeSession(configuration) })
            }
            with.submenu = submenu
            with.isEnabled = enabled
            items.append(with)
        }
        items.append(ClosureMenuItem("Claude Settings…") {
            model.opensSettingsTab = true
            openSettings()
        })
        return items
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, enabled: Bool = true, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire(_:)), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire(_: Any?) { run() }
}
