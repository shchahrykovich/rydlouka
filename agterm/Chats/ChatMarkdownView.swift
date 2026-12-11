import agtermCore
import SwiftUI

/// What an agent, a script or Rydlouka wrote in a chat, with its Markdown drawn.
struct ChatMarkdownView: View {
    let text: String
    let chromeText: Color

    var body: some View {
        ChatBlocks(blocks: ChatMarkdown.blocks(of: text), chromeText: chromeText)
    }
}

struct ChatText: View {
    let text: AttributedString

    var body: some View {
        Text(text).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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
            ChatText(text: text)
        case .heading(let text, let level):
            ChatText(text: text)
                .font(.system(size: level == 1 ? 18 : level == 2 ? 16 : 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        case .code(let code):
            ChatText(text: AttributedString(code))
                .font(.system(size: 12, design: .monospaced))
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
                ChatText(text: rows[row][column])
                    .fontWeight(row == 0 ? .semibold : nil)
                    .multilineTextAlignment(table.columns[column].text)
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
    var text: TextAlignment {
        switch self {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }
}
