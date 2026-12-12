import AppKit
import ClaudeUsage
import SwiftUI

/// Claude tab: the Claude Code configurations. Each is a folder with its own login, settings, skills and limits.
struct ClaudeSettingsView: View {
    let model: ClaudeUsageModel
    let actions: AppActions
    @State private var selection = ClaudeConfiguration.defaultID
    @State private var adding = false
    @State private var note: String?

    private var selected: ClaudeConfiguration { model.configurations[selection] ?? model.configurations.all[0] }

    var body: some View {
        Form {
            Section {
                ForEach(model.configurations.all) { configuration in
                    Button { selection = configuration.id } label: {
                        ClaudeConfigurationRow(configuration: configuration, model: model, isSelected: configuration.id == selected.id)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(configuration.id == selected.id ? .isSelected : [])
                    .accessibilityIdentifier("settings-claude-configuration-\(configuration.id)")
                }
                HStack {
                    Button("Add Configuration…") { adding = true }
                        .accessibilityIdentifier("settings-claude-add")
                    Spacer()
                    Button("Remove from List") { remove(selected) }
                        .disabled(selected.isDefault)
                        .help(selected.isDefault ? "Default is Claude Code's own folder and stays in the list"
                            : "Takes it off this list. The folder and its sessions stay on disk.")
                        .accessibilityIdentifier("settings-claude-remove")
                }
            } header: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Configurations")
                    SettingHint("Each one is a Claude Code folder with its own login, settings, skills and limits.")
                }
            } footer: {
                if let problem = note ?? model.problem {
                    Text(problem).font(.caption).foregroundStyle(.red).accessibilityIdentifier("settings-claude-note")
                }
            }
            ClaudeConfigurationDetails(configuration: selected, model: model, actions: actions, note: $note)
                .id(selected.id)
            Section("New sessions") {
                Picker(selection: newSession) {
                    ForEach(model.configurations.all) { Text($0.name).tag($0.id) }
                } label: {
                    Text("New Claude session uses")
                    Text("File ▸ New Claude Session With starts one with another configuration")
                }
                .accessibilityIdentifier("settings-claude-new-session")
            }
        }
        .formStyle(.grouped)
        .task { await model.refresh() }
        .sheet(isPresented: $adding) {
            AddClaudeConfigurationSheet(model: model) { added, isNew in
                selection = added.id
                note = nil
                if isNew { actions.logIn(added, again: false) }
            }
        }
    }

    private var newSession: Binding<String> {
        Binding { model.configurations.forNewSession.id } set: { id in
            apply { $0.newSession = id }
        }
    }

    private func remove(_ configuration: ClaudeConfiguration) {
        Task {
            do {
                try await model.remove(configuration)
                (selection, note) = (ClaudeConfiguration.defaultID, nil)
            } catch { note = error.localizedDescription }
        }
    }

    private func apply(_ change: @escaping @Sendable (inout ClaudeConfigurations) throws -> Void) {
        Task {
            do {
                try await model.change(change)
                note = nil
            } catch { note = error.localizedDescription }
        }
    }
}

private struct ClaudeConfigurationRow: View {
    let configuration: ClaudeConfiguration
    let model: ClaudeUsageModel
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(configuration.name).fontWeight(.semibold)
                    if model.configurations.all.count > 1, model.configurations.forNewSession.id == configuration.id {
                        Text("for new sessions")
                            .font(.system(size: 10.5))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.25), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(configuration.folder).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if !model.present.contains(configuration.id), model.isLoaded {
                Text("No folder").foregroundStyle(.orange)
            } else if let week = ClaudeLimitNumbers(week: model.weeks[configuration.id], plan: model.snapshots[configuration.id]?.plan, now: Date()).week {
                Text("\(week.text) of the week").foregroundStyle(.secondary)
            } else if model.accounts[configuration.id] == nil, model.isLoaded {
                Text("Not logged in").foregroundStyle(.orange)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .padding(.horizontal, -8)
    }
}

/// The fields of one configuration. Text is saved when the field loses focus or on Return.
private struct ClaudeConfigurationDetails: View {
    let configuration: ClaudeConfiguration
    let model: ClaudeUsageModel
    let actions: AppActions
    @Binding var note: String?
    @State private var name: String
    @State private var arguments: String
    @FocusState private var focus: Field?

    private enum Field { case name, arguments }

    init(configuration: ClaudeConfiguration, model: ClaudeUsageModel, actions: AppActions, note: Binding<String?>) {
        self.configuration = configuration
        self.model = model
        self.actions = actions
        _note = note
        _name = State(initialValue: configuration.name)
        _arguments = State(initialValue: configuration.arguments)
    }

    var body: some View {
        Section(configuration.name) {
            TextField("Name", text: $name)
                .focused($focus, equals: .name)
                .onSubmit(saveTexts)
                .accessibilityIdentifier("settings-claude-name")
            LabeledContent("Folder") {
                HStack {
                    path(configuration.folder)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: configuration.path)]) }
                        .disabled(!model.present.contains(configuration.id))
                }
            }
            LabeledContent {
                HStack {
                    let account = model.accounts[configuration.id]
                    Text(account ?? "Not logged in").foregroundStyle(account == nil ? .orange : .secondary).lineLimit(1).truncationMode(.middle)
                    Button(account == nil ? "Log In…" : "Log In Again…") { actions.logIn(configuration, again: account != nil) }
                        .disabled(!actions.canOpenClaudeSession || !model.present.contains(configuration.id))
                        .accessibilityIdentifier("settings-claude-login")
                }
            } label: {
                Text("Login")
                Text("Opens a session in which Claude Code asks you to log in")
            }
            LabeledContent("Claude command") {
                HStack {
                    path(configuration.command)
                    if configuration.command != ClaudeConfiguration.standard.command {
                        Button("Use Default") { update { $0.command = ClaudeConfiguration.standard.command } }
                    }
                    Button("Choose…") { chooseCommand() }
                }
            }
            TextField(text: $arguments, prompt: Text("For example: --model opus")) {
                Text("Arguments")
                Text("Added to each start of Claude")
            }
            .focused($focus, equals: .arguments)
            .onSubmit(saveTexts)
            .accessibilityIdentifier("settings-claude-arguments")
            Toggle("Show limits in the status bar", isOn: toggle(\.showsLimits))
                .accessibilityIdentifier("settings-claude-shows-limits")
            Toggle("Count its sessions in Usage", isOn: toggle(\.countsSessions))
                .accessibilityIdentifier("settings-claude-counts-sessions")
        }
        .onChange(of: focus) { old, _ in
            if old != nil { saveTexts() }
        }
        .onDisappear(perform: saveTexts)
    }

    private func path(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
    }

    private func saveTexts() {
        let (name, arguments) = (name.trimmingCharacters(in: .whitespacesAndNewlines), arguments.trimmingCharacters(in: .whitespacesAndNewlines))
        guard name != configuration.name || arguments != configuration.arguments else { return }
        update { ($0.name, $0.arguments) = (name, arguments) }
    }

    private func toggle(_ field: WritableKeyPath<ClaudeConfiguration, Bool> & Sendable) -> Binding<Bool> {
        Binding { configuration[keyPath: field] } set: { isOn in update { $0[keyPath: field] = isOn } }
    }

    private func update(_ change: @escaping @Sendable (inout ClaudeConfiguration) -> Void) {
        let id = configuration.id
        Task {
            do {
                try await model.change { list in
                    guard var changed = list[id] else { return }
                    change(&changed)
                    try list.update(changed)
                }
                note = nil
            } catch { note = error.localizedDescription }
        }
    }

    private func chooseCommand() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: ClaudeConfiguration.expand("~/.local/bin"))
        panel.message = "Choose the Claude Code program"
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        let home = NSHomeDirectory() + "/"
        update { $0.command = path.hasPrefix(home) ? "~/" + path.dropFirst(home.count) : path }
    }
}

/// Adds a configuration: a new folder with copies of the settings of Default, or a folder that is there.
private struct AddClaudeConfigurationSheet: View {
    let model: ClaudeUsageModel
    /// The second value is true for a new folder, which has no login yet.
    let onAdd: (ClaudeConfiguration, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isNew = true
    @State private var copied = Set(ClaudeConfigurations.CopiedItem.allCases)
    @State private var folder: String?
    @State private var problem: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a Claude Configuration").font(.headline)
            HStack(spacing: 12) {
                Text("Name")
                TextField("", text: $name, prompt: Text("For example: Work"))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Name")
                    .accessibilityIdentifier("settings-claude-add-name")
            }
            Picker("Folder", selection: $isNew) {
                Text("Create a new folder").tag(true)
                Text("Use a folder that I already have").tag(false)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("settings-claude-add-kind")
            GroupBox {
                Group {
                    if isNew { newFolder } else { existingFolder }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-claude-add-problem")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Create and Log In" : "Add") { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || name.trimmingCharacters(in: .whitespaces).isEmpty || (!isNew && folder == nil))
                    .accessibilityIdentifier("settings-claude-add-confirm")
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: name) { problem = nil }
        .onChange(of: isNew) { problem = nil }
    }

    private var newFolder: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ClaudeConfigurations.suggestedFolder(for: name)).font(.system(size: 12, design: .monospaced))
                .opacity(name.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1)
            Text("Copy from Default:").foregroundStyle(.secondary)
            copy(.settings, "Settings and hooks")
            copy(.instructions, "Your instructions (CLAUDE.md)")
            copy(.skills, "Skills, agents and commands")
            SettingHint("The login and the past sessions are never copied.")
        }
    }

    private var existingFolder: some View {
        HStack {
            Text(folder ?? "No folder chosen")
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(folder == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Choose…") { choose() }
        }
        .help("Nothing in the folder changes")
    }

    private func copy(_ item: ClaudeConfigurations.CopiedItem, _ title: String) -> some View {
        Toggle(title, isOn: Binding { copied.contains(item) } set: { if $0 { copied.insert(item) } else { copied.remove(item) } })
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.message = "Choose a Claude Code folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = (url.path as NSString).abbreviatingWithTildeInPath
        problem = nil
    }

    private func add() {
        let (name, folder, isNew, copied) = (name, folder, isNew, copied)
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let added = try await model.change { list in
                    isNew ? try list.create(name: name, folder: ClaudeConfigurations.suggestedFolder(for: name), copying: copied)
                        : try list.add(name: name, folder: folder ?? "")
                }
                dismiss()
                onAdd(added, isNew)
            } catch { problem = error.localizedDescription }
        }
    }
}
