import agtermCore
import SwiftUI

/// Settings ▸ General ▸ Sessions: where the folder of each workspace itself is.
struct WorkspaceFolderSettingRow: View {
    let model: SettingsModel

    private var template: Binding<String> {
        Binding(get: { model.settings.workspaceFolderTemplate ?? "" },
                set: { model.setWorkspaceFolderTemplate($0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0) })
    }

    private var isUnusable: Bool {
        model.settings.workspaceFolderTemplate != nil && model.settings.workspaceDirectory(named: "workspace", home: NSHomeDirectory()) == nil
    }

    var body: some View {
        // an example path as the prompt was read as a value that is set
        TextField(text: template, prompt: Text("not set")) {
            Text("Workspace folder")
                .help("The folder of a workspace itself. \(AppSettings.workspaceFolderToken) stands for the workspace's name")
        }
        .accessibilityIdentifier("settings-workspace-folder")
        if isUnusable {
            Text("The folder must start with / or ~").font(.system(size: 11)).foregroundStyle(.red)
        } else {
            SettingHint("New sessions of a workspace open in its folder, and Claude Code started there also gets the workspace's folders. "
                + "Example: ~/Projects/workspaces/\(AppSettings.workspaceFolderToken). Not set: they open where the setting above says.")
        }
    }
}
