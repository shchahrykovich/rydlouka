import ClaudeUsage
import SwiftUI

/// The messages of one agent, with the tool calls between them closed until they are clicked.
struct UsageTranscriptView: View {
    let session: UsageSession
    let detail: SessionDetail
    @State private var laneID = SessionDetail.Lane.main
    @State private var texts: [Int: EventText]?
    @State private var failure: String?

    private struct Request: Hashable {
        var lane: String
        var updatedAt: Date
    }

    var body: some View {
        let lane = detail.lanes.first { $0.id == laneID } ?? detail.lanes[0]
        Group {
            if let texts {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        HStack {
                            Spacer()
                            UsageLanePicker(lanes: detail.lanes, selection: $laneID)
                        }
                        ForEach(lane.events.indices, id: \.self) { i in
                            TranscriptRow(event: lane.events[i], text: texts[i], startsAnswer: startsAnswer(i, lane.events), isMain: lane.id == SessionDetail.Lane.main)
                        }
                    }
                    .padding(.vertical, 28)
                    .usageWidth()
                }
            } else {
                UsageNotice(text: failure ?? "Reading the transcript…", isWorking: failure == nil)
            }
        }
        .task(id: Request(lane: laneID, updatedAt: session.updatedAt)) {
            let (path, lane) = (session.transcript, laneID)
            let found = await Background.run(.userInitiated) { Result { try SessionReader.texts(transcript: path, lane: lane) } }
            guard !Task.isCancelled else { return }
            switch found {
            case let .success(value): (texts, failure) = (value, nil)
            case let .failure(error): (texts, failure) = (nil, error.localizedDescription)
            }
        }
        .onChange(of: laneID) { texts = nil }
    }

    /// The name stands only at the first of Claude's answers after a message of the user.
    private func startsAnswer(_ i: Int, _ events: [SessionDetail.Event]) -> Bool {
        guard let before = events[..<i].last(where: { $0.kind != .compact && $0.kind != .error }) else { return true }
        return before.kind == .prompt || before.kind == .report
    }
}

private struct TranscriptRow: View {
    let event: SessionDetail.Event
    let text: EventText?
    let startsAnswer: Bool
    let isMain: Bool
    @State private var isOpen = false

    private static let userColor = UsageColor.good
    private static let claudeColor = Color(red: 0.94, green: 0.63, blue: 0.49)

    var body: some View {
        switch event.kind {
        case .prompt: message(isMain ? "You" : "Task", Self.userColor)
        case .report: message("Subagent", Self.userColor)
        case .answer:
            // an answer that only calls tools has no text of its own
            if hasText { message(startsAnswer ? "Claude" : "", Self.claudeColor) }
        case .tool: step
        case .compact: note("Claude Code compacted the context here")
        case .error: note(event.text ?? event.error ?? "The model did not answer")
        }
    }

    private var hasText: Bool { !(text?.text ?? event.text ?? "").isEmpty }

    private func message(_ name: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).fontWeight(.semibold).foregroundStyle(color).frame(width: 72, alignment: .leading)
            Text(text?.text ?? event.text ?? "")
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).usageSecondary().padding(.leading, 84)
    }

    private var step: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 10) {
                    Text(event.tool.map { ToolRow.server(of: $0)?.tool ?? $0 } ?? "Tool").fontWeight(.medium)
                    Text(event.text ?? "").lineLimit(1).opacity(0.66).frame(maxWidth: .infinity, alignment: .leading)
                    if event.isError { Text("failed").foregroundStyle(.orange) }
                    Text(UsageFormat.dollars(event.costMicros)).monospacedDigit().opacity(0.66)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            if isOpen {
                VStack(alignment: .leading, spacing: 10) {
                    if let input = text?.input { code(input) }
                    if let output = text?.output { code(output + (text?.outputIsCut == true ? "\n…" : "")) }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).opacity(0.05))
        .padding(.leading, 84)
        .padding(.vertical, -6)
    }

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, design: .monospaced))
            .opacity(0.8)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
