import agtermCore
import AppKit
import SwiftUI

enum ChatColor {
    static let mention = Color(red: 0.04, green: 0.52, blue: 1)
}

/// A chat: the messages of the user, of Rydlouka and of the agents, and the field to write in.
struct ChatPage: View {
    let center: ChatCenter
    let channel: ChatChannel
    let chromeText: Color
    let actions: AppActions
    /// False while a palette or picker owns the keyboard; the field takes it back when that ends.
    let keyboardFree: Bool
    let onClose: () -> Void

    private var chats: Chats { center.chats }
    private var number: Int { channel.number }

    var body: some View {
        let workspace = center.home(of: channel)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(channel.title).font(.system(size: 17, weight: .semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                Text("Chat \(number) · \(workspace?.name ?? "all workspaces") · agents write here with \(ForkBranding.cliName) chat send \(number)")
                    .font(.system(size: 11.5)).opacity(0.65).lineLimit(1).textSelection(.enabled)
                    .accessibilityIdentifier("chat-summary")
            }
            .padding(.horizontal, 24)
            .frame(height: 52)
            PageLine()
            ChatMessages(center: center, channel: channel, workspace: workspace, chromeText: chromeText, actions: actions)
            ChatField(center: center, channel: channel, workspace: workspace, chromeText: chromeText, keyboardFree: keyboardFree,
                      onFailure: fail, onClose: onClose)
                .padding(.horizontal, 24)
                .padding(.bottom, 14)
        }
        .font(.system(size: 13))
        .onAppear(perform: open)
        .onChange(of: chats.unread[number]) { if NSApp.isActive { open() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in open() }
    }

    private func open() {
        do { try chats.open(number) } catch { fail(error) }
    }

    private func fail(_ error: any Error) { actions.showChatFailure(error, in: NSApp.keyWindow) }
}

private struct ChatMessages: View {
    let center: ChatCenter
    let channel: ChatChannel
    let workspace: Workspace?
    let chromeText: Color
    let actions: AppActions

    private var chats: Chats { center.chats }

    var body: some View {
        let messages = chats.loaded[channel.number] ?? []
        let waits = chats.waiting(in: channel.number)
        let names = (workspace?.folders.map(\.name) ?? []) + center.automations(of: channel).map(\.id) + [ChatMention.assistant]
        ScrollViewReader { scroll in
            list(messages, waits: waits, names: names)
                // what the user just wrote is always on screen
                .onChange(of: messages.last { $0.author == .user }?.id) { _, id in
                    if id == messages.last?.id { scroll.scrollTo(Self.end, anchor: .bottom) }
                }
        }
    }

    private static let end = "end"

    private func list(_ messages: [ChatMessage], waits: [(session: UUID, wait: Chats.Wait)], names: [String]) -> some View {
        ScrollView {
            // not a lazy stack: it guesses the heights of long messages and scrolls past the end
            VStack(alignment: .leading, spacing: 16) {
                if chats.hasEarlier[channel.number] == true {
                    Button("Show earlier messages") { try? chats.loadEarlier(channel.number) }
                        .accessibilityIdentifier("chat-earlier")
                }
                if messages.isEmpty, chats.loaded[channel.number] != nil { introduction }
                ForEach(messages) { message in
                    ChatMessageRow(message: message, folders: names, chromeText: chromeText, openSession: opener(message.session))
                }
                ForEach(waits, id: \.session) { item in
                    ChatWaitRow(name: name(of: item.session), command: item.wait.command, since: item.wait.since, chromeText: chromeText,
                                openSession: { actions.show(terminalSession: item.session) })
                }
                if let activity = chats.activity[channel.number] {
                    ChatTypingRow(automation: center.answering[channel.number], step: activity, chromeText: chromeText,
                                  stop: { center.stop(channel.number) })
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(Self.end)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("chat-messages")
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(channel.title).font(.system(size: 20, weight: .semibold))
            Text(workspace.map { "Every agent in \($0.name) can write here. You can write too: Rydlouka answers and helps with the sessions of this workspace." }
                ?? """
                Every agent and automation on this Mac can write here. You can write too: Rydlouka answers and helps with the sessions of all \
                workspaces. Name an automation with @ to ask it.
                """)
                .opacity(0.75)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat-empty")
    }

    private func name(of session: UUID) -> String {
        let store = actions.library.store(forSession: session)
        return store?.folder(ofSession: session)?.name ?? store?.session(withID: session)?.displayName ?? "Agent"
    }

    private func opener(_ session: UUID?) -> (() -> Void)? {
        guard let session, actions.library.windowID(forSession: session) != nil else { return nil }
        return { actions.show(terminalSession: session) }
    }
}

private struct ChatMessageRow: View {
    let message: ChatMessage
    let folders: [String]
    let chromeText: Color
    let openSession: (() -> Void)?

    var body: some View {
        ChatRow(author: message.author, name: message.name, at: message.at, chromeText: chromeText, openSession: openSession,
                isAutomation: message.author == .agent && message.session == nil && folders.contains(message.name)) {
            if message.author != .user { note }
            Group {
                if message.author == .user { ChatText(text: typed) } else { ChatMarkdownView(text: message.text, chromeText: chromeText) }
            }
            .frame(maxWidth: 680, alignment: .leading)
            if message.author == .user { note }
        }
        .accessibilityIdentifier("chat-message-\(message.id)")
    }

    @ViewBuilder private var note: some View {
        if let note = message.note {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(RouterColor.online)
                    .accessibilityHidden(true)
                Text(note).opacity(0.75)
            }
            .font(.system(size: 12))
        }
    }

    /// The user's own text stays as it was typed, with the names in color.
    private var typed: AttributedString {
        ChatMention.pieces(of: message.text, folders: folders).reduce(into: AttributedString()) { text, piece in
            var part = AttributedString(piece.text)
            if piece.isFolder {
                part.backgroundColor = ChatColor.mention.opacity(0.22)
                part.foregroundColor = ChatColor.mention
                part.font = .system(size: 13, weight: .medium)
            }
            text += part
        }
    }
}

/// The icon of the app; its drawing is a little smaller than the image.
private struct AssistantPicture: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: size, height: size)
    }
}

/// The picture and the name of who wrote, beside what they wrote.
private struct ChatRow<Content: View>: View {
    let author: ChatMessage.Author
    let name: String
    /// nil while it is being written.
    let at: Date?
    let chromeText: Color
    let openSession: (() -> Void)?
    var isAutomation = false
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            picture
                .font(.system(size: 11, weight: .bold))
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(chromeText.opacity(author == .assistant || author == .app ? 0 : 0.14)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let openSession {
                        Button(action: openSession) { Text(name).fontWeight(.bold) }
                            .buttonStyle(.plain)
                            .toolTip("Open the session")
                            .accessibilityHint("Opens the session")
                    } else {
                        Text(name).fontWeight(.bold)
                    }
                    if let at {
                        Text(Self.time(at)).font(.system(size: 11)).opacity(0.6)
                    } else {
                        HStack(spacing: 6) {
                            Text("is typing").font(.system(size: 12)).opacity(0.75)
                            TypingDots()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                content
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var picture: some View {
        switch author {
        case .user: Text("You")
        case .assistant, .app: AssistantPicture(size: 34)
        case .agent: Image(systemName: isAutomation ? WindowView.automations.symbolName : "terminal").font(.system(size: 14, weight: .regular))
        }
    }

    private static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// An agent that cannot go on without an answer in its terminal.
private struct ChatWaitRow: View {
    let name: String
    let command: String?
    let since: Date
    let chromeText: Color
    let openSession: () -> Void

    var body: some View {
        ChatRow(author: .agent, name: name, at: since, chromeText: chromeText, openSession: openSession) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().frame(width: 8, height: 8).accessibilityHidden(true)
                        Text("Waits for your answer").font(.system(size: 12))
                    }
                    .foregroundStyle(RouterColor.attention)
                    if let command {
                        Text(command).font(.system(size: 12.5, design: .monospaced)).lineLimit(3).textSelection(.enabled)
                    }
                }
                Spacer(minLength: 0)
                Button("Open Session", action: openSession).accessibilityIdentifier("chat-open-session")
            }
            .padding(.leading, 12)
            .padding([.trailing, .vertical], 10)
            .background(RoundedRectangle(cornerRadius: 8).fill(RouterColor.attention.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(RouterColor.attention.opacity(0.45)))
            .frame(maxWidth: 560, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat-waits")
        }
    }
}

/// Rydlouka, or an automation, while it works on an answer, with what it does now.
private struct ChatTypingRow: View {
    let automation: String?
    let step: String
    let chromeText: Color
    let stop: () -> Void

    var body: some View {
        ChatRow(author: automation == nil ? .assistant : .agent, name: automation ?? ForkBranding.assistantName, at: nil, chromeText: chromeText,
                openSession: nil, isAutomation: automation != nil) {
            HStack(spacing: 8) {
                if !step.isEmpty { Text(step).font(.system(size: 12)).opacity(0.75).lineLimit(1) }
                Button("Stop", action: stop).controlSize(.small).accessibilityIdentifier("chat-stop")
            }
        }
        .accessibilityIdentifier("chat-activity")
    }
}

private struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: isStill)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate / 1.2
            HStack(spacing: 3) {
                ForEach(0 ..< 3, id: \.self) { dot in
                    let wave = isStill ? 0.5 : max(0, sin((turn - Double(dot) * 0.15) * 2 * .pi))
                    Circle().frame(width: 4, height: 4).opacity(0.3 + 0.6 * wave).offset(y: isStill ? 0 : -2 * wave)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The field of a chat. `@` opens the list of who can be named above it: Rydlouka, the folders of the workspace and the automations.
private struct ChatField: View {
    let center: ChatCenter
    let channel: ChatChannel
    let workspace: Workspace?
    let chromeText: Color
    let keyboardFree: Bool
    let onFailure: (any Error) -> Void
    let onClose: () -> Void
    @State private var picked = 0
    /// Esc closes the list for the name being typed.
    @State private var listIsClosed = false
    @FocusState private var focused: Bool

    private var draft: Binding<String> {
        Binding { center.drafts[channel.number] ?? "" } set: { center.drafts[channel.number] = $0 }
    }

    private var choices: [ChatChoice]? {
        listIsClosed ? nil : ChatMention.choices(for: draft.wrappedValue, among: workspace?.folders ?? [],
                                                 automations: center.automations(of: channel), canAddFolder: workspace != nil)
    }

    var body: some View {
        let choices = choices
        VStack(alignment: .leading, spacing: 8) {
            if let choices { list(choices) }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(prompt, text: draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .padding(.vertical, 4)
                    .focused($focused)
                    .onSubmit { submit(choices) }
                    .onKeyPress(keys: [.return]) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        return NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil) ? .handled : .ignored
                    }
                    .onKeyPress(.upArrow) { step(-1, choices) }
                    .onKeyPress(.downArrow) { step(1, choices) }
                    .onKeyPress(.tab) { pick(choices) }
                    .onKeyPress(.escape) {
                        if choices == nil { onClose() } else { listIsClosed = true }
                        return .handled
                    }
                    .accessibilityIdentifier("chat-field")
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 28, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(ChatColor.mention))
                }
                .buttonStyle(.plain)
                .opacity(isEmpty ? 0.5 : 1)
                .disabled(isEmpty)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("chat-send")
            }
            .padding(.leading, 12)
            .padding([.trailing, .vertical], 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(chromeText.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(chromeText.opacity(0.18)))
        }
        .onChange(of: draft.wrappedValue) { _, text in
            picked = 0
            if ChatMention.typed(in: text) == nil { listIsClosed = false }
        }
        // after the page itself, which takes the keyboard when it appears
        .task(id: keyboardFree) {
            guard keyboardFree else { return }
            focused = true
            guard !isEmpty else { return }
            // the field selects its text when it gets the keyboard; the next key would replace a draft
            try? await Task.sleep(for: .milliseconds(50))
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
        }
    }

    private var prompt: String {
        let hasAutomations = !center.automations(of: channel).isEmpty
        if workspace != nil { return "Write to Rydlouka, or @ a folder\(hasAutomations ? " or an automation" : "")" }
        return hasAutomations ? "Write to Rydlouka, or @ an automation" : "Write to Rydlouka"
    }

    private var isEmpty: Bool { draft.wrappedValue.allSatisfy(\.isWhitespace) }

    private func list(_ choices: [ChatChoice]) -> some View {
        VStack(spacing: 0) {
            if choices.isEmpty { note }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                            button(for: choice, isPicked: index == position(in: choices))
                        }
                    }
                }
                .frame(height: Self.choiceHeight * min(CGFloat(choices.count), 8.5))
                .onChange(of: picked) { if !choices.isEmpty { scroll.scrollTo(choices[position(in: choices)].id) } }
            }
        }
        .padding(5)
        .frame(maxWidth: 440)
        .background(RoundedRectangle(cornerRadius: 9).fill(chromeText.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(chromeText.opacity(0.18)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Who the message is for")
        .accessibilityIdentifier("chat-agents")
    }

    private static let choiceHeight: CGFloat = 28

    private func button(for choice: ChatChoice, isPicked: Bool) -> some View {
        Button { take(choice) } label: {
            line(of: choice)
                .padding(.horizontal, 10)
                .frame(height: Self.choiceHeight)
                .background(RoundedRectangle(cornerRadius: 5).fill(isPicked ? ChatColor.mention.opacity(0.35) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("chat-choice-\(choice.id)")
    }

    private func line(of choice: ChatChoice) -> some View {
        let (title, detail) = switch choice {
        case .assistant: (ForkBranding.assistantName, "Helps with the terminal")
        case .folder(let folder): (folder.name, state(of: folder))
        case .automation(let node): (node.id, AutomationText.capitalized(node.words))
        case .addFolder: ("Add Folder…", "\(workspace?.name ?? "") has no folders yet")
        }
        return HStack(spacing: 8) {
            Group {
                switch choice {
                case .assistant: AssistantPicture(size: 20)
                case .folder: Image(systemName: "folder")
                case .automation: Image(systemName: WindowView.automations.symbolName)
                case .addFolder: Image(systemName: "folder.badge.plus")
                }
            }
            .frame(width: 18)
            Text(title).fontWeight(.medium).lineLimit(1)
            Spacer(minLength: 8)
            Text(detail).font(.system(size: 12)).opacity(0.65).lineLimit(1)
        }
    }

    private var note: some View {
        Text(workspace.map { "No folder of \($0.name) and no automation has this in its name." }
            ?? "No automation has this in its name. Name folders in the channel of their workspace, or ask \(ForkBranding.assistantName) here.")
            .font(.system(size: 12)).opacity(0.75)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("chat-no-choice")
    }

    private func state(of folder: WorkspaceFolder) -> String {
        workspace.flatMap { center.agents.session(of: folder, in: $0) } == nil ? "Claude will start there" : "Claude is open there"
    }

    private func position(in choices: [ChatChoice]) -> Int { min(picked, choices.count - 1) }

    private func step(_ by: Int, _ choices: [ChatChoice]?) -> KeyPress.Result {
        guard let choices, !choices.isEmpty else { return .ignored }
        picked = (picked + by + choices.count) % choices.count
        return .handled
    }

    private func pick(_ choices: [ChatChoice]?) -> KeyPress.Result {
        guard let choices, !choices.isEmpty else { return .ignored }
        take(choices[position(in: choices)])
        return .handled
    }

    private func take(_ choice: ChatChoice) {
        switch choice {
        case .assistant: insert(ChatMention.assistant)
        case .folder(let folder): insert(folder.name)
        case .automation(let node): insert(node.id)
        case .addFolder: addFolder()
        }
    }

    private func addFolder() {
        guard let id = workspace?.id else { return }
        // after the key press: the panel runs its own event loop
        Task {
            do { if let folder = try center.addFolder(to: id) { insert(folder.name) } } catch { onFailure(error) }
            focused = true
        }
    }

    private func insert(_ name: String) {
        let text = draft.wrappedValue
        guard let at = text.lastIndex(of: "@") else { return }
        draft.wrappedValue = text[...at] + name + " "
        focused = true
    }

    private func submit(_ choices: [ChatChoice]?) {
        if pick(choices) == .ignored { send() }
        focused = true
    }

    private func send() {
        guard !isEmpty else { return }
        let text = draft.wrappedValue
        draft.wrappedValue = ""
        Task {
            do { try await center.say(text, in: channel.number) } catch { onFailure(error) }
        }
    }
}
