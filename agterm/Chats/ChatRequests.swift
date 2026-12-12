import agtermCore
import ClaudeUsage
import SwiftUI

/// What waits for the user in a chat: the calls Rydlouka was refused, and the automations that may not read their secrets yet.
/// Each card goes when its cause does, so none outlives it.
struct ChatRequests: View {
    let center: ChatCenter
    let channel: ChatChannel
    let actions: AppActions
    let onFailure: (any Error) -> Void

    var body: some View {
        let permission = center.permissions[channel.number]
        let waiting = center.automations(of: channel).filter(\.waitsForPermission)
        if permission != nil || !waiting.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let permission { refused(permission) }
                ForEach(waiting) { secrets(of: $0) }
            }
        }
    }

    private func refused(_ permission: ChatCenter.Permission) -> some View {
        card(icon: "lock.shield") {
            Text("\(ForkBranding.assistantName) was not allowed to run:")
            // the whole call, however long: what the user allows is never cut off
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(permission.denials.enumerated()), id: \.offset) { _, denial in
                        Text(denial.shown).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
            let wider = permission.denials.compactMap(\.wider)
            Text(wider.isEmpty ? "Allow runs exactly this, once, and she goes on."
                 : "Allow lets her use \(wider.joined(separator: " and ")) until her answer ends.")
                .font(.system(size: 11.5)).toned(wider.isEmpty ? .plain : .attention)
        } buttons: {
            Button("Deny") { center.deny(channel.number) }.buttonStyle(AutomationButtonStyle())
                .accessibilityIdentifier("chat-permission-deny")
            Button("Allow") { center.allow(channel.number) }.buttonStyle(AutomationButtonStyle(kind: .attention))
                .accessibilityIdentifier("chat-permission-allow")
        }
    }

    private func secrets(of node: AutomationNode) -> some View {
        card(icon: "key") {
            Text("The automation \(node.id) waits for your OK to read \(Set(node.job.secretEnv.values).sorted().joined(separator: ", ")).")
        } buttons: {
            Button("Allow…") {
                Task { if let why = await actions.allow(node.job) { onFailure(AutomationError(why)) } }
            }
            .buttonStyle(AutomationButtonStyle(kind: .attention))
            .accessibilityIdentifier("chat-automation-allow")
        }
    }

    private func card(icon: String, @ViewBuilder text: () -> some View, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon).opacity(0.7).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4, content: text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            buttons()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background { RoundedRectangle(cornerRadius: 8).opacity(0.05) }
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(lineWidth: 1).opacity(0.08) }
    }
}
