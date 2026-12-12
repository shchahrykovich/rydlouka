import agtermCore
import SwiftUI

/// The names of the secrets and who reads them, in one table. No value is ever shown.
struct AutomationsSecrets: View {
    let snapshot: AutomationSnapshot
    let place: AutomationsPlace
    @State private var query = ""

    private struct Row: Identifiable {
        let name: String
        let line: String
        let usedBy: [String]
        let isMissing: Bool
        let set: AutomationsPlace.SecretEntry
        var id: String { name }
    }

    var body: some View {
        let rows = (snapshot.missingSecrets.map { name, jobs in
            Row(name: name, line: "It has no value yet.", usedBy: jobs, isMissing: true, set: .init(name: name, isNew: true))
        } + snapshot.secrets.map { secret in
            Row(name: secret.name, line: secret.problem.map { "It cannot be read: \($0)." } ?? secret.description ?? "", usedBy: secret.usedBy,
                isMissing: secret.problem != nil, set: .init(name: secret.name, description: secret.description ?? "", isNew: false))
        }).filter { PageSearchField.matches(query, in: [$0.name, $0.line] + $0.usedBy) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                PageSearchField(prompt: "Filter", query: $query, label: "Filter the secrets", identifier: "automations-secrets-filter")
                Text("Values stay in the login keychain and are never shown. A job reads one only after you allow it.")
                    .font(.system(size: 12)).opacity(0.6).lineLimit(2)
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 0) {
                    if snapshot.secrets.isEmpty, snapshot.missingSecrets.isEmpty {
                        Text("No secrets yet. When a job needs a token, ask \(ForkBranding.assistantName) to give it one by name, and enter the value here.")
                            .opacity(0.65).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        columns { Text("Name") } usedBy: { Text("Used by") } button: { Color.clear.frame(height: 1) }
                            .font(.system(size: 12)).opacity(0.6).padding(.vertical, 7)
                        ForEach(rows) { row in
                            Rectangle().opacity(0.07).frame(height: 1)
                            self.row(row)
                        }
                        if rows.isEmpty { Text("No secrets match.").opacity(0.65).padding(12).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(lineWidth: 1).opacity(0.1) }
                .frame(maxWidth: 980, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("automations-secrets")
    }

    private func row(_ row: Row) -> some View {
        columns {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
                if !row.line.isEmpty { Text(row.line).font(.system(size: 12)).toned(row.isMissing ? .attention : .plain).fixedSize(horizontal: false, vertical: true) }
            }
        } usedBy: {
            if row.usedBy.isEmpty {
                Text("Not used").font(.system(size: 12)).opacity(0.6)
            } else {
                AutomationFlowLayout(spacing: 4) { ForEach(row.usedBy, id: \.self) { AutomationChip($0) } }
            }
        } button: {
            if row.isMissing {
                Button("Set Value…") { place.secret = row.set }.buttonStyle(AutomationButtonStyle(kind: .attention))
                    .accessibilityIdentifier("automations-secret-\(row.name)")
            } else {
                Button("Replace…") { place.secret = row.set }.buttonStyle(.borderless).opacity(0.75)
                    .accessibilityIdentifier("automations-secret-\(row.name)")
            }
        }
        .padding(.vertical, 9)
    }

    private func columns(@ViewBuilder name: () -> some View, @ViewBuilder usedBy: () -> some View, @ViewBuilder button: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 16) {
            name().frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
            usedBy().frame(maxWidth: .infinity, alignment: .leading)
            button().frame(width: 90, alignment: .trailing)
        }
        .padding(.horizontal, 12)
    }
}

/// Small views in rows, each row as wide as the space.
struct AutomationFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1] = (last.indices + [index], last.width + spacing + size.width, max(last.height, size.height))
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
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
