import agtermCore
import AppKit
import SwiftUI

/// What the sheet of a page or terminal app edits.
@MainActor
@Observable
final class ResourceForm {
    enum Purpose { case add, edit, convert }

    let purpose: Purpose
    let isPage: Bool
    let title: String
    var address = ""
    var command = ""
    var directory = ""
    var name = ""
    var start = ResourceStart.click
    var stopAfter: Int?
    /// nil is the usual one.
    var symbol: String?
    var failure: String?
    @ObservationIgnored private let subject: ResourceSheet.Subject
    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let actions: AppActions
    @ObservationIgnored private let original: (command: String, address: String, symbol: String?)

    init?(_ subject: ResourceSheet.Subject, store: AppStore, actions: AppActions) {
        (self.subject, self.store, self.actions) = (subject, store, actions)
        stopAfter = ResourceRule.defaultIdleMinutes
        switch subject {
        case .addPage(let workspace, _):
            guard let place = store.workspaceName(workspace) else { return nil }
            (purpose, isPage, title) = (.add, true, "Add Web Page to “\(place)”")
            original = ("", "", nil)
        case .addApp(let workspace, let folder):
            guard let place = store.workspaceName(workspace) else { return nil }
            (purpose, isPage, title) = (.add, false, "Add Terminal App to “\(place)”")
            original = ("", "", nil)
            directory = folder?.path ?? store.workspaces.first { $0.id == workspace }?.folderOfTheSameName?.path
                ?? actions.resolvedNewSessionCwd(in: workspace, store: store)
        case .edit(let id):
            guard let session = store.session(withID: id) else { return nil }
            let rule = actions.resourceRule(of: session)
            isPage = session.content == .page
            purpose = session.resource == nil ? .convert : .edit
            title = session.resource == nil ? "Make Terminal App of “\(session.displayName)”" : "Edit “\(session.displayName)”"
            original = (rule.command ?? "", session.pageURL?.absoluteString ?? "", rule.symbol)
            (command, address, symbol) = original
            directory = rule.directory ?? ""
            name = session.displayName
            start = rule.start
            stopAfter = rule.idleMinutes
        }
    }

    var shownSymbol: String {
        var rule = ResourceRule(command: command)
        rule.symbol = symbol
        return rule.symbolName(isPage: isPage)
    }

    var namePrompt: String { isPage ? ResourceAddress.url(address)?.host ?? "Name" : command.trimmedOrNil ?? "Name" }
    var canSave: Bool { (isPage ? address : command).trimmedOrNil != nil }

    /// What saving does to what runs now.
    var note: String? {
        guard case .edit(let id) = subject else { return nil }
        if purpose == .convert { return "The terminal starts again with this command." }
        guard store.session(withID: id)?.isStopped == false else { return nil }
        if isPage { return address == original.address ? nil : "The page opens again at the new address." }
        return command == original.command ? nil : "The terminal starts again with the new command."
    }

    func save() -> Bool {
        var edit = ResourceEdit()
        edit.name = name.trimmedOrNil
        edit.start = start
        edit.stopAfter = stopAfter ?? 0
        if symbol != original.symbol { edit.symbol = symbol ?? "" }
        do {
            if isPage {
                guard let url = ResourceAddress.url(address) else { throw ResourceRefusal("this is not the address of a web page") }
                if address != original.address { edit.url = url }
            } else {
                edit.command = command.trimmedOrNil
                edit.directory = directory.trimmedOrNil
            }
            switch subject {
            case .addPage(let workspace, let folder):
                let url = edit.url
                try url.map { _ = try actions.addResource(.page($0), edit, at: ResourcePlace(workspace: workspace, folder: folder?.id, opens: true), in: store) }
            case .addApp(let workspace, let folder):
                _ = try actions.addResource(.app(command), edit, at: ResourcePlace(workspace: workspace, folder: folder?.id, opens: true), in: store)
            case .edit(let id):
                if edit.name == store.session(withID: id)?.displayName { edit.name = nil }
                try actions.changeResource(id, edit, in: store)
            }
            store.noteUserActivity()
            return true
        } catch {
            failure = AutomationText.capitalized(error.localizedDescription)
            return false
        }
    }

    static func duration(_ minutes: Int) -> String {
        guard minutes >= 60, minutes % 60 == 0 else { return "\(minutes) minute\(minutes == 1 ? "" : "s")" }
        return "\(minutes / 60) hour\(minutes == 60 ? "" : "s")"
    }
}

/// Adds or changes a web page or a terminal app of a workspace.
struct ResourceSheet: View {
    enum Subject {
        case addPage(workspace: UUID, folder: WorkspaceFolder?)
        case addApp(workspace: UUID, folder: WorkspaceFolder?)
        case edit(session: UUID)
    }

    @Bindable var form: ResourceForm
    let close: () -> Void
    @State private var choosesSymbol = false
    @FocusState private var isMainFieldFocused: Bool

    static func present(_ form: ResourceForm, in window: NSWindow) {
        let sheet = NSWindow()
        sheet.styleMask = [.titled]
        sheet.title = form.title
        sheet.contentViewController = NSHostingController(rootView: ResourceSheet(form: form) { [weak window, weak sheet] in
            sheet.map { window?.endSheet($0) }
        })
        window.beginSheet(sheet)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(form.title).font(.headline).lineLimit(1)
            Form {
                if form.isPage {
                    TextField("Address:", text: $form.address, prompt: Text("stats.example.com"))
                        .focused($isMainFieldFocused)
                        .accessibilityIdentifier("resource-address")
                } else {
                    TextField("Command:", text: $form.command, prompt: Text("ssh build.example.com"))
                        .focused($isMainFieldFocused)
                        .accessibilityIdentifier("resource-command")
                    LabeledContent("Folder:") {
                        HStack {
                            TextField("", text: $form.directory).labelsHidden().accessibilityLabel("Folder").accessibilityIdentifier("resource-folder")
                            Button("Choose…", action: chooseFolder)
                        }
                    }
                }
                TextField("Name:", text: $form.name, prompt: Text(form.namePrompt)).accessibilityIdentifier("resource-name")
                LabeledContent("Icon:") { symbolButton }
                Picker("Start:", selection: $form.start) {
                    Text("When I click it").tag(ResourceStart.click)
                    Text("With \(ForkBranding.assistantName)").tag(ResourceStart.launch)
                    Text(form.isPage ? "Always keep it open" : "Always run, and start again if it ends").tag(ResourceStart.always)
                }
                .accessibilityIdentifier("resource-start-rule")
                Picker("Stop when not used for:", selection: $form.stopAfter) {
                    ForEach(stopChoices, id: \.self) { Text(ResourceForm.duration($0)).tag(Int?.some($0)) }
                    Divider()
                    Text("Never stop").tag(Int?.none)
                }
                .disabled(form.start == .always)
                .accessibilityIdentifier("resource-stop-after")
            }
            if let note = form.note { Text(note).foregroundStyle(.secondary) }
            if let failure = form.failure { Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(form.purpose == .add ? "Add" : "Save") { if form.save() { close() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.canSave)
                    .accessibilityIdentifier("resource-save")
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear { isMainFieldFocused = true }
    }

    private var stopChoices: [Int] {
        guard let own = form.stopAfter, !ResourceRule.idleChoices.contains(own) else { return ResourceRule.idleChoices }
        return (ResourceRule.idleChoices + [own]).sorted()
    }

    private var symbolButton: some View {
        Button { choosesSymbol = true } label: {
            Image(systemName: form.shownSymbol).frame(width: 20, height: 16)
        }
        .accessibilityLabel("Icon")
        .accessibilityIdentifier("resource-symbol")
        .popover(isPresented: $choosesSymbol, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 9), spacing: 4) {
                    ForEach(ResourceSymbols.choices, id: \.name) { choice in
                        Button { pick(choice.name) } label: {
                            Image(systemName: choice.name).font(.system(size: 15)).frame(width: 30, height: 28)
                                .background(form.shownSymbol == choice.name ? Color.accentColor.opacity(0.3) : .clear, in: .rect(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(choice.title)
                        .accessibilityLabel(choice.title)
                    }
                }
                Button("Use Built-in Icon") { pick(nil) }.disabled(form.symbol == nil)
            }
            .padding(12)
        }
    }

    private func pick(_ symbol: String?) {
        form.symbol = symbol
        choosesSymbol = false
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = DirectoryPanelDefaults.url(paths: form.directory)
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let path = panel.url?.path { form.directory = path }
    }
}

private extension String {
    var trimmedOrNil: String? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
