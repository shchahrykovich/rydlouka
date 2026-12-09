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
