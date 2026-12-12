import agtermCore
import AppKit
import SwiftUI

/// What an agent, a script or Rydlouka wrote in a chat, with its Markdown drawn.
struct ChatMarkdownView: View {
    let text: String
    let chromeText: Color

    var body: some View {
        ChatBlocks(blocks: ChatMarkdown.blocks(of: text), chromeText: chromeText)
    }
}

/// Chat text in an `NSTextView`: a selectable SwiftUI `Text` opens a link only on ⌘-click and shows no link cursor.
struct ChatText: View {
    let text: AttributedString
    let color: Color
    var size: CGFloat = ChatLayout.text
    var weight: NSFont.Weight = .regular
    var monospaced = false
    var alignment: NSTextAlignment = .left

    var body: some View {
        let descent = -font([]).descender
        // SwiftUI reads no baseline from an `NSView`, and a bubble aligns its time to the text's last one
        ChatTextView(chat: self).alignmentGuide(.lastTextBaseline) { $0.height - descent }
    }

    fileprivate var attributed: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.alignment = alignment
        let result = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attributes: [NSAttributedString.Key: Any] = [
                .font: run[AttributeScopes.AppKitAttributes.FontAttribute.self] ?? font(intent),
                .foregroundColor: run[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self] ?? NSColor(color),
                .paragraphStyle: paragraph,
            ]
            if let background = run[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] { attributes[.backgroundColor] = background }
            if let link = run.link {
                if ChatMarkdown.opensOnClick(link) { attributes[.link] = link } else { attributes[.toolTip] = link.absoluteString }
            }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return result
    }

    private func font(_ intent: InlinePresentationIntent) -> NSFont {
        let font = monospaced || intent.contains(.code) ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        var traits = font.fontDescriptor.symbolicTraits
        if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
        if intent.contains(.emphasized) { traits.insert(.italic) }
        return traits == font.fontDescriptor.symbolicTraits ? font : NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: size) ?? font
    }
}

extension ChatText: @MainActor Equatable {
    static func == (lhs: ChatText, rhs: ChatText) -> Bool {
        (lhs.text, lhs.color, lhs.size, lhs.weight, lhs.monospaced, lhs.alignment) == (rhs.text, rhs.color, rhs.size, rhs.weight, rhs.monospaced, rhs.alignment)
    }
}

private struct ChatTextView: NSViewRepresentable {
    let chat: ChatText

    final class Coordinator {
        var shown: ChatText?
        var string = NSAttributedString()
        var sizes: [CGFloat: CGSize] = [:]

        func string(for chat: ChatText) -> NSAttributedString {
            if shown != chat { (shown, string, sizes) = (chat, chat.attributed, [:]) }
            return string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context _: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let string = context.coordinator.string(for: chat)
        if view.textStorage?.isEqual(to: string) == false { view.textStorage?.setAttributedString(string) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: NSTextView, context: Context) -> CGSize? {
        // a zero-width container is an unbounded one to TextKit, which would report the text as unable to shrink
        let width = proposal.width.flatMap { $0.isFinite ? max($0, 1) : nil } ?? .greatestFiniteMagnitude
        let coordinator = context.coordinator
        let string = coordinator.string(for: chat)
        if let size = coordinator.sizes[width] { return size }
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let size = CGSize(width: used.width.rounded(.up), height: used.height.rounded(.up))
        coordinator.sizes[width] = size
        return size
    }
}

private struct ChatBlocks: View {
    let blocks: [ChatMarkdown.Block]
    let chromeText: Color
    var spacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                ChatBlock(block: block, chromeText: chromeText)
            }
        }
    }
}

private struct ChatBlock: View {
    let block: ChatMarkdown.Block
    let chromeText: Color

    var body: some View {
        switch block {
        case .text(let text):
            ChatText(text: text, color: chromeText)
        case .heading(let text, let level):
            ChatText(text: text, color: chromeText, size: level == 1 ? 18 : level == 2 ? 16 : 14, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
        case .code(let code):
            ChatText(text: AttributedString(code), color: chromeText, size: 12, monospaced: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 6).fill(chromeText.opacity(0.07)))
        case .table(let table):
            ChatTable(table: table, chromeText: chromeText)
        case .list(let items):
            // not a `Grid`: it reports too small a height for wrapped items, and the end of the chat is then out of reach
            let widest = items.map(\.marker).max { $0.count < $1.count } ?? ""
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 7) {
                        Text(widest).hidden()
                            .overlay(alignment: .trailing) { Text(item.marker).fixedSize() }
                            .monospacedDigit().opacity(0.75)
                        ChatBlocks(blocks: item.blocks, chromeText: chromeText, spacing: 4)
                    }
                }
            }
        case .quote(let blocks):
            ChatBlocks(blocks: blocks, chromeText: chromeText)
                .opacity(0.8)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(chromeText.opacity(0.3)).frame(width: 3) }
        case .rule:
            Rectangle().fill(chromeText.opacity(0.18)).frame(height: 1)
        }
    }
}

private struct ChatTable: View {
    let table: ChatMarkdown.Table
    let chromeText: Color

    var body: some View {
        let rows = [table.header] + table.rows
        ChatTableLayout(columns: table.columns) {
            ForEach(0 ..< rows.count * table.columns.count, id: \.self) { index in
                let (row, column) = index.quotientAndRemainder(dividingBy: table.columns.count)
                ChatText(text: rows[row][column], color: chromeText, weight: row == 0 ? .semibold : .regular,
                         alignment: table.columns[column].text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            ForEach(table.rows.indices, id: \.self) { _ in Rectangle().fill(chromeText.opacity(0.18)) }
        }
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(chromeText.opacity(0.18)))
    }
}

/// The cells row by row, then the line above each row after the first. `Grid` offers all columns the same width, so it wraps a long cell
/// beside two short ones.
private struct ChatTableLayout: Layout {
    let columns: [ChatMarkdown.Table.Alignment]

    private func rows(_ subviews: Subviews) -> Int { (subviews.count + 1) / (columns.count + 1) }

    private func widths(_ subviews: Subviews, in width: CGFloat) -> [CGFloat] {
        let ideal = columns.indices.map { column in
            (0 ..< rows(subviews)).map { Double(subviews[$0 * columns.count + column].sizeThatFits(.unspecified).width.rounded(.up)) }.max() ?? 0
        }
        return ChatMarkdown.Table.widths(ideal, in: width).map { CGFloat($0) }
    }

    private func heights(_ subviews: Subviews, _ widths: [CGFloat]) -> [CGFloat] {
        (0 ..< rows(subviews)).map { row in
            widths.indices.map { subviews[row * columns.count + $0].sizeThatFits(.init(width: widths[$0], height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let widths = widths(subviews, in: proposal.width ?? .infinity)
        return CGSize(width: widths.reduce(0, +), height: heights(subviews, widths).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let widths = widths(subviews, in: bounds.width), heights = heights(subviews, widths)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            var x = bounds.minX
            for (column, width) in widths.enumerated() {
                let (anchor, part): (UnitPoint, CGFloat) = switch columns[column] {
                case .left: (.topLeading, 0)
                case .center: (.top, 0.5)
                case .right: (.topTrailing, 1)
                }
                subviews[row * columns.count + column].place(at: CGPoint(x: x + width * part, y: y), anchor: anchor,
                                                             proposal: .init(width: width, height: height))
                x += width
            }
            if row > 0 {
                subviews[heights.count * columns.count + row - 1].place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: 1))
            }
            y += height
        }
    }
}

private extension ChatMarkdown.Table.Alignment {
    var text: NSTextAlignment {
        switch self {
        case .left: .left
        case .center: .center
        case .right: .right
        }
    }
}
