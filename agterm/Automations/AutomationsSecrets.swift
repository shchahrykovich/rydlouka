import agtermCore
import SwiftUI

/// The names of the secrets and who reads them. No value is ever shown.
struct AutomationsSecrets: View {
    let snapshot: AutomationSnapshot
    let place: AutomationsPlace

    var body: some View {
        let known = Set(snapshot.secrets.map(\.name))
        let missing = Dictionary(grouping: snapshot.jobs.flatMap { node in Set(node.job.secretEnv.values).map { (name: $0, job: node.id) } }, by: \.name)
            .filter { !known.contains($0.key) }.sorted { $0.key < $1.key }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Values live in the login keychain. Rydlouka never shows a value, and a run's log has <secret NAME> in its place. "
                    + "A job reads a secret only after you allowed it with Touch ID or your password.")
                    .font(.system(size: 12.5)).opacity(0.7).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                ForEach(missing, id: \.key) { name, jobs in
                    row(name, "It has no value yet.", usedBy: jobs.map(\.job).sorted(), isMissing: true) { place.secret = .init(name: name, isNew: true) }
                }
                ForEach(snapshot.secrets) { secret in
                    row(secret.name, secret.problem.map { "It cannot be read: \($0)." } ?? secret.description ?? "", usedBy: secret.usedBy, isMissing: secret.problem != nil) {
                        place.secret = .init(name: secret.name, description: secret.description ?? "", isNew: false)
                    }
                }
                if missing.isEmpty, snapshot.secrets.isEmpty {
                    Text("No secrets yet. When a job needs a token, ask \(ForkBranding.assistantName) to give it one by name, and enter the value here.").opacity(0.65)
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("automations-secrets")
    }

    private func row(_ name: String, _ line: String, usedBy: [String], isMissing: Bool, set: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "key").opacity(0.7).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                if !line.isEmpty { Text(line).font(.system(size: 12)).toned(isMissing ? .attention : .plain) }
            }
            Spacer(minLength: 8)
            Text(usedBy.isEmpty ? "Not used" : usedBy.joined(separator: ", ")).font(.system(size: 12)).opacity(0.65).lineLimit(2).multilineTextAlignment(.trailing)
            Button(isMissing ? "Set Value…" : "Replace…", action: set)
                .buttonStyle(AutomationButtonStyle(kind: isMissing ? .attention : .plain))
                .accessibilityIdentifier("automations-secret-\(name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background { RoundedRectangle(cornerRadius: 8).opacity(0.05) }
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(lineWidth: 1).opacity(0.08) }
    }
}

struct AutomationSecretSheet: View {
    let entry: AutomationsPlace.SecretEntry
    let center: AutomationCenter
    @State private var value = ""
    @State private var description = ""
    @State private var failure: String?
    @State private var isSaving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(entry.isNew ? "Set the secret \(entry.name)" : "Replace the secret \(entry.name)").font(.headline)
            Form {
                SecureField("Value", text: $value).accessibilityIdentifier("automations-secret-value")
                TextField("Description", text: $description, prompt: Text("What it is for, and where a new one comes from"))
            }
            if let failure { Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(isSaving || value.isEmpty && description == entry.description)
                    .accessibilityIdentifier("automations-secret-save")
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { description = entry.description }
    }

    private func save() {
        isSaving = true
        Task {
            let response = await center.perform(.setSecret(entry.name, value: value.isEmpty ? nil : value, description: description == entry.description ? nil : description))
            isSaving = false
            if response.ok { dismiss() } else { failure = response.error }
        }
    }
}
