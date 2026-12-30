import SwiftUI

/// SessionClosingToggles are the settings of General ▸ Sessions about what closes a session.
struct SessionClosingToggles: View {
    let model: SettingsModel
    let closeSessionHelp: String

    var body: some View {
        Toggle(isOn: Binding(get: { model.settings.confirmCloseSession ?? false }, set: { model.setConfirmCloseSession($0 ? true : nil) })) {
            Text("Confirm before closing a session").help(closeSessionHelp)
        }
        .accessibilityIdentifier("settings-confirm-close-session")
        Toggle(isOn: Binding(get: { model.settings.closeDevServersWithProgram ?? true }, set: { model.setCloseDevServersWithProgram($0 ? nil : false) })) {
            Text("Close dev servers with the program that started them")
                .help("When Claude Code or another program ends, the dev servers it started under its session close too. Off keeps them running")
        }
        .accessibilityIdentifier("settings-close-dev-servers")
    }
}
