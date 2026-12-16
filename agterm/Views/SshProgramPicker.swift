import agtermCore
import SwiftUI

struct SshProgramPicker: View {
    let model: SettingsModel

    var body: some View {
        Picker(selection: Binding(get: { model.settings.sshProgram }, set: { model.setSshProgram($0) })) {
            Text("System").tag(String?.none)
            ForEach(SshProgram.installed(selected: model.settings.sshProgram), id: \.self) { program in
                Text(SshProgram.isInstalled(program) ? program : "\(program) (not found)").tag(String?.some(program))
            }
        } label: {
            Text("ssh program").help("The ssh that connects to other Macs and servers. New connections use it at once")
        }
        .accessibilityIdentifier("settings-ssh-program")
    }
}
