import agtermCore
import AppKit
import SwiftUI

enum ChatColor {
    static let mention = Color(red: 0.04, green: 0.52, blue: 1)
    /// The bubble of the user's own messages.
    static let mine = mention.opacity(0.24)

    /// The name above a bubble: blue for Rydlouka, one of four other colors for each agent, so two agents in a row differ.
    @MainActor static func name(of author: ChatMessage.Author, _ name: String) -> Color {
        let pairs: [(dark: (Double, Double, Double), light: (Double, Double, Double))] = [
            ((0.58, 0.74, 0.92), (0.05, 0.38, 0.78)),
            ((0.89, 0.69, 0.45), (0.62, 0.36, 0.04)),
            ((0.45, 0.80, 0.76), (0.0, 0.46, 0.44)),
            ((0.92, 0.62, 0.74), (0.70, 0.17, 0.41)),
            ((0.74, 0.66, 0.95), (0.44, 0.29, 0.78)),
        ]
        let index = author == .agent ? 1 + name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % (pairs.count - 1) : 0
        let (red, green, blue) = GhosttyApp.shared.terminalThemeIsDark ? pairs[index].dark : pairs[index].light
        return Color(red: red, green: green, blue: blue)
    }
}

/// A chat: the messages of the user, of Rydlouka and of the agents, and the field to write in.
struct ChatPage: View {
    let center: ChatCenter
    let channel: ChatChannel
    let chromeText: Color
    let actions: AppActions
    /// False while a palette or picker owns the keyboard; the field takes it back when that ends.
    let keyboardFree: Bool
    /// `AppStore.chatRequests`.
    let request: Int
    let onClose: () -> Void

    @State private var isDropTarget = false

    private var chats: Chats { center.chats }
    private var number: Int { channel.number }

    var body: some View {
        let workspace = center.home(of: channel)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(workspace?.name ?? "All workspaces") — \(channel.title)").font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text("Chat \(number) · agents write here with \(ForkBranding.cliName) chat send \(number)")
                    .font(.system(size: 11.5)).opacity(0.65).lineLimit(1).textSelection(.enabled)
                    .accessibilityIdentifier("chat-summary")
            }
            .padding(.horizontal, 24)
            .frame(height: 52)
            PageLine()
            ChatMessages(center: center, channel: channel, workspace: workspace, chromeText: chromeText, actions: actions)
            ChatRequests(center: center, channel: channel, actions: actions, onFailure: fail)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            ChatField(center: center, channel: channel, workspace: workspace, chromeText: chromeText, keyboardFree: keyboardFree,
                      request: request, onFailure: fail, onClose: onClose)
                .padding(.horizontal, 24)
                .padding(.bottom, 14)
        }
        .font(.system(size: 13))
        .overlay {
            ChatFileCatcher(onFiles: { center.attach($0, to: number) }, onTargeted: { isDropTarget = $0 })
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 12).strokeBorder(ChatColor.mention, lineWidth: 2)
                    .background(RoundedRectangle(cornerRadius: 12).fill(ChatColor.mention.opacity(0.08)))
                    .overlay { Text("Drop to attach to the message").font(.system(size: 15, weight: .medium)) }
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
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
            // lazy: an eager stack laid out every loaded message, about a second for a chat of 100, before the page showed
            LazyVStack(alignment: .leading, spacing: 0) {
                if chats.hasEarlier[channel.number] == true {
                    Button("Show earlier messages") { try? chats.loadEarlier(channel.number) }
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("chat-earlier")
                }
                if messages.isEmpty, chats.loaded[channel.number] != nil { introduction }
                ForEach(Array(zip(messages, ChatRun.runs(of: messages))), id: \.0.id) { message, run in
                    VStack(spacing: 0) {
                        if let day = run.day { ChatDay(date: day, chromeText: chromeText).padding(.top, 14) }
                        ChatMessageRow(message: message, run: run, folders: names, isAutomation: center.isAutomation(message),
                                       icon: icon(of: message), chromeText: chromeText, openSession: opener(message.session))
                            .padding(.top, run.isFirst ? 14 : 3)
                    }
                }
                ForEach(waits, id: \.session) { item in
                    ChatWaitRow(name: name(of: item.session), command: item.wait.command, since: item.wait.since, icon: icon(of: item.session),
                                chromeText: chromeText, openSession: { actions.show(terminalSession: item.session) })
                        .padding(.top, 14)
                }
                if let activity = chats.activity[channel.number] {
                    ChatTypingRow(automation: center.answering[channel.number], step: activity, chromeText: chromeText,
                                  stop: { center.stop(channel.number) })
                        .padding(.top, 14)
                }
            }
            .frame(maxWidth: ChatLayout.column)
            .padding(.horizontal, 24)
            .padding(.top, 2)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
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
        .padding(.top, 14)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat-empty")
    }

    private func icon(of message: ChatMessage) -> NSImage? {
        message.author == .agent ? icon(of: message.session) : nil
    }

    /// The icon of the agent's workspace, as the sidebar shows it.
    private func icon(of session: UUID?) -> NSImage? {
        guard let session, let store = actions.library.store(forSession: session),
              let name = store.workspace(forSession: session)?.icon?.imageName(marked: false, dark: GhosttyApp.shared.terminalThemeIsDark)
        else { return nil }
        return RowIconImages.shared.image(named: name)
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

enum ChatLayout {
    /// The column of the messages and the field, in the middle of a wide page.
    static let column: CGFloat = 760
    static let bubble: CGFloat = 560
    static let text: CGFloat = 14
    /// Below the last line of a bubble.
    static let bubbleBottom: CGFloat = 7
}

/// Where a message sits among its neighbours. A run of one author's messages shows the name on its first bubble and
/// the picture beside its last; a new day starts with a line of its own.
struct ChatRun: Equatable {
    /// The day shown above the message, when it is the first of that day.
    var day: Date?
    var isFirst: Bool
    var isLast: Bool

    /// Messages more than this apart start a new run, as they would in a messenger.
    static let runGap: TimeInterval = 600

    static func runs(of messages: [ChatMessage], calendar: Calendar = .current) -> [ChatRun] {
        func joins(_ earlier: ChatMessage, _ later: ChatMessage) -> Bool {
            earlier.author == later.author && earlier.name == later.name && calendar.isDate(earlier.at, inSameDayAs: later.at)
                && later.at.timeIntervalSince(earlier.at) < runGap
        }
        return messages.indices.map { index in
            let message = messages[index]
            let previous = index > messages.startIndex ? messages[index - 1] : nil
            let next = index + 1 < messages.endIndex ? messages[index + 1] : nil
            let sameDay = previous.map { calendar.isDate($0.at, inSameDayAs: message.at) } ?? false
            return ChatRun(day: sameDay ? nil : message.at, isFirst: previous.map { !joins($0, message) } ?? true,
                             isLast: next.map { !joins(message, $0) } ?? true)
        }
    }
}

/// The day of the messages under it, once, in the middle of the column.
private struct ChatDay: View {
    let date: Date
    let chromeText: Color

    var body: some View {
        Text(Self.title(date))
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(Capsule().fill(chromeText.opacity(0.08)))
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }

    private static func title(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let day = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        return date.formatted(calendar.isDate(date, equalTo: .now, toGranularity: .year) ? day : day.year())
    }
}

private struct ChatMessageRow: View {
    let message: ChatMessage
    let run: ChatRun
    let folders: [String]
    let isAutomation: Bool
    let icon: NSImage?
    let chromeText: Color
    let openSession: (() -> Void)?

    var body: some View {
        ChatRow(author: message.author, name: message.name, at: message.at, chromeText: chromeText, openSession: openSession,
                isAutomation: isAutomation, isFirst: run.isFirst, isLast: run.isLast, icon: icon,
                copyText: message.text.isEmpty ? nil : message.text) {
            if message.author != .user { note }
            if !message.text.isEmpty {
                if message.author == .user { ChatText(text: typed, color: chromeText) } else { ChatMarkdownView(text: message.text, chromeText: chromeText) }
            }
            if !message.files.isEmpty { ChatFileList(files: message.files, chromeText: chromeText) }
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
                part.appKit.backgroundColor = NSColor(ChatColor.mention.opacity(0.22))
                part.appKit.foregroundColor = NSColor(ChatColor.mention)
                part.appKit.font = .systemFont(ofSize: ChatLayout.text, weight: .medium)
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

/// One bubble: the user's on the right, everyone else's on the left beside the picture of who wrote.
private struct ChatRow<Content: View>: View {
    let author: ChatMessage.Author
    let name: String
    /// nil while it is being written.
    let at: Date?
    let chromeText: Color
    let openSession: (() -> Void)?
    var isAutomation = false
    var isFirst = true
    var isLast = true
    var icon: NSImage?
    /// A bubble that asks for something, drawn in this color.
    var tint: Color?
    /// What the copy button beside the bubble puts on the clipboard; nil for a bubble without one.
    var copyText: String?
    @ViewBuilder let content: Content
    @State private var isHovered = false
    @State private var copied = false

    private var isMine: Bool { author == .user }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if isMine {
                Spacer(minLength: 64)
            } else {
                Group { if isLast { picture } else { Color.clear } }
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
            }
            bubble
                // on the bubble itself, not on its frame, which is wider than a short message
                .overlay(alignment: isMine ? .bottomLeading : .bottomTrailing) {
                    copyButton.offset(x: isMine ? -Self.copyWidth - 4 : Self.copyWidth + 4)
                }
                .frame(maxWidth: ChatLayout.bubble, alignment: isMine ? .trailing : .leading)
            if !isMine { Spacer(minLength: 64) }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 3) {
            if isFirst, !isMine { title }
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) { content }
                    .font(.system(size: ChatLayout.text))
                if let at {
                    Text(at.formatted(date: .omitted, time: .shortened)).font(.system(size: 11)).opacity(0.6).fixedSize()
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.top, isFirst && !isMine ? 6 : ChatLayout.bubbleBottom)
        .padding(.bottom, ChatLayout.bubbleBottom)
        .background(shape.fill(tint.map { $0.opacity(0.1) } ?? (isMine ? ChatColor.mine : chromeText.opacity(0.08))))
        .overlay { if let tint { shape.strokeBorder(tint.opacity(0.45)) } }
    }

    private static var copyWidth: CGFloat { 24 }

    /// Shown while the pointer is over the row, beside the bubble's lower corner.
    @ViewBuilder private var copyButton: some View {
        if let copyText {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copyText, forType: .string)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 12))
                    .frame(width: Self.copyWidth, height: Self.copyWidth).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered || copied ? 0.7 : 0)
            .allowsHitTesting(isHovered)
            .toolTip("Copy the message")
            .accessibilityLabel("Copy the message")
            .accessibilityIdentifier("chat-copy")
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }

    @ViewBuilder private var title: some View {
        let label = Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(ChatColor.name(of: author, name))
        if let openSession {
            Button(action: openSession) { label }
                .buttonStyle(.plain)
                .toolTip("Open the session")
                .accessibilityHint("Opens the session")
        } else {
            label
        }
    }

    /// Rounded, with a smaller corner where bubbles of one run meet and a small one beside the picture.
    private var shape: UnevenRoundedRectangle {
        let round: CGFloat = 16
        let top: CGFloat = isFirst ? round : 6
        let bottom: CGFloat = isLast ? 4 : 6
        return isMine
            ? UnevenRoundedRectangle(topLeadingRadius: round, bottomLeadingRadius: round, bottomTrailingRadius: bottom, topTrailingRadius: top)
            : UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: round, topTrailingRadius: round)
    }

    @ViewBuilder private var picture: some View {
        switch author {
        case .user: EmptyView()
        case .assistant, .app: AssistantPicture(size: 36)
        case .agent:
            if let icon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 22, height: 22)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(chromeText.opacity(0.14)))
            } else {
                Image(systemName: isAutomation ? WindowView.automations.symbolName : "terminal").font(.system(size: 14))
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(chromeText.opacity(0.14)))
            }
        }
    }
}

/// An agent that cannot go on without an answer in its terminal.
private struct ChatWaitRow: View {
    let name: String
    let command: String?
    let since: Date
    let icon: NSImage?
    let chromeText: Color
    let openSession: () -> Void

    var body: some View {
        ChatRow(author: .agent, name: name, at: since, chromeText: chromeText, openSession: openSession, icon: icon, tint: RouterColor.attention) {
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
                TypingDots()
                Text(step.isEmpty ? "is typing" : step).font(.system(size: 12)).opacity(0.75).lineLimit(1)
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
    let request: Int
    let onFailure: (any Error) -> Void
    let onClose: () -> Void
    @State private var picked = 0
    /// Esc closes the list for the name being typed.
    @State private var listIsClosed = false
    @FocusState private var focused: Bool
    @State private var place = Place()

    private final class Place {
        weak var view: NSView?
    }

    private struct PlaceView: NSViewRepresentable {
        let place: Place

        func makeNSView(context _: Context) -> NSView {
            let view = NSView()
            place.view = view
            return view
        }

        func updateNSView(_ view: NSView, context _: Context) { place.view = view }
    }

    private struct FocusTrigger: Equatable {
        let keyboardFree: Bool
        let request: Int
    }

    private var draft: Binding<String> {
        Binding { center.drafts[channel.number] ?? "" } set: { center.drafts[channel.number] = $0 }
    }

    private var files: [URL] { center.attachments[channel.number] ?? [] }

    private var choices: [ChatChoice]? {
        listIsClosed ? nil : ChatMention.choices(for: draft.wrappedValue, among: workspace?.folders ?? [],
                                                 automations: center.automations(of: channel), canAddFolder: workspace != nil)
    }

    var body: some View {
        let choices = choices
        VStack(alignment: .leading, spacing: 8) {
            if let choices { list(choices) }
            VStack(alignment: .leading, spacing: 4) {
                if !files.isEmpty {
                    ChatPendingFiles(files: files, chromeText: chromeText) { url in center.attachments[channel.number]?.removeAll { $0 == url } }
                        .padding(.top, 4)
                }
                HStack(alignment: .bottom, spacing: 4) {
                    Button(action: startName) {
                        Image(systemName: "at").font(.system(size: 14, weight: .medium)).frame(width: 30, height: 30).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .opacity(0.75)
                    .toolTip("Who the message is for")
                    .accessibilityLabel("Who the message is for")
                    .accessibilityIdentifier("chat-name")
                    Button(action: chooseFiles) {
                        Image(systemName: "paperclip").font(.system(size: 14, weight: .medium)).frame(width: 26, height: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(0.75)
                    .toolTip("Attach files; you can also drop or paste them")
                    .accessibilityLabel("Attach files")
                    .accessibilityIdentifier("chat-attach")
                    TextField(prompt, text: draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: ChatLayout.text))
                        .lineLimit(1...8)
                        .padding(.vertical, 6)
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
                        Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(ChatColor.mention))
                    }
                    .buttonStyle(.plain)
                    .opacity(canSend ? 1 : 0.5)
                    .disabled(!canSend)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("chat-send")
                }
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 20).fill(chromeText.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(chromeText.opacity(0.18)))
        }
        .frame(maxWidth: ChatLayout.column)
        .frame(maxWidth: .infinity)
        .onChange(of: draft.wrappedValue) { _, text in
            picked = 0
            if ChatMention.typed(in: text) == nil { listIsClosed = false }
        }
        // after the page itself, which takes the keyboard when it appears
        .task(id: FocusTrigger(keyboardFree: keyboardFree, request: request)) {
            guard keyboardFree, !hasKeyboard else { return }
            // `focused` alone does not say it: it stays true after a click on a message's text, SwiftUI can join false and true into
            // no change, and it drops the request while the window is still putting in a field just shown
            for _ in 0..<50 where !hasKeyboard {
                if focused {
                    focused = false
                    guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return }
                }
                focused = true
                guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return }
            }
            guard hasKeyboard, !isEmpty else { return }
            await moveToEnd()
        }
        .background(PlaceView(place: place))
    }

    private var hasKeyboard: Bool { focused && (place.view?.window?.firstResponder as? NSTextView)?.isFieldEditor == true }

    /// The field selects its text when it gets the keyboard; the next key would replace a draft.
    private func moveToEnd() async {
        try? await Task.sleep(for: .milliseconds(50))
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
    }

    /// The `@` button types `@`, which opens the list of who can be named.
    private func startName() {
        let text = draft.wrappedValue
        draft.wrappedValue = text + (text.isEmpty || text.last?.isWhitespace == true ? "@" : " @")
        listIsClosed = false
        let hadKeyboard = focused
        focused = true
        if !hadKeyboard { Task { await moveToEnd() } }
    }

    private var prompt: String {
        let hasAutomations = !center.automations(of: channel).isEmpty
        if workspace != nil { return "Write to Rydlouka, or @ a folder\(hasAutomations ? " or an automation" : "")" }
        return hasAutomations ? "Write to Rydlouka, or @ an automation" : "Write to Rydlouka"
    }

    private var isEmpty: Bool { draft.wrappedValue.allSatisfy(\.isWhitespace) }
    private var canSend: Bool { !isEmpty || !files.isEmpty }

    private func chooseFiles() {
        ChatFiles.choose(in: NSApp.keyWindow) { urls in
            center.attach(urls, to: channel.number)
            focused = true
        }
    }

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
        guard canSend else { return }
        let (text, files) = (draft.wrappedValue, files)
        draft.wrappedValue = ""
        center.attachments[channel.number] = nil
        Task {
            do {
                try await center.say(text, files: files, in: channel.number)
            } catch {
                // nothing was sent: the message comes back to be fixed
                if draft.wrappedValue.isEmpty { draft.wrappedValue = text }
                if center.attachments[channel.number] == nil { center.attachments[channel.number] = files }
                onFailure(error)
            }
        }
    }
}
