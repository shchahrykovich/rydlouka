#if canImport(Darwin)
import Foundation

/// ChatMarkdown splits what an agent or a script wrote in a chat into the blocks that the chat draws.
public enum ChatMarkdown {
    public indirect enum Block: Equatable, Sendable {
        /// Paragraphs that follow each other are one text, so the user can select them together.
        case text(AttributedString)
        case heading(AttributedString, level: Int)
        case code(String)
        case table(Table)
        case list([Item])
        case quote([Block])
        case rule
    }

    public struct Item: Equatable, Sendable {
        public let marker: String
        public let blocks: [Block]
    }

    public struct Table: Equatable, Sendable {
        public enum Alignment: Equatable, Sendable { case left, center, right }

        public let columns: [Alignment]
        public let header: [AttributedString]
        public let rows: [[AttributedString]]

        /// The widths of the columns: each as it wants to be, and when that is too wide, the widest ones share what the others leave.
        public static func widths(_ ideal: [Double], in width: Double) -> [Double] {
            guard ideal.reduce(0, +) > width else { return ideal }
            var (widths, left, count) = (ideal, width, ideal.count)
            for column in ideal.indices.sorted(by: { ideal[$0] < ideal[$1] }) {
                widths[column] = min(ideal[column], max(0, left) / Double(count))
                left -= widths[column]
                count -= 1
            }
            return widths
        }
    }

    /// Anything may write a chat, an agent misled by a page it read included, so a click opens only a web page, a mail
    /// or a file in VibeViewer; a `file:` link would launch whatever it names.
    public static func opensOnClick(_ url: URL) -> Bool {
        ["http", "https", "mailto", "vibeviewer"].contains(url.scheme?.lowercased() ?? "")
    }

    private typealias Component = PresentationIntent.IntentType

    /// A paragraph, a cell or another block without blocks in it, with what holds it, outermost first.
    private struct Leaf {
        let path: [Component]
        var text: AttributedString
    }

    public static func blocks(of source: String) -> [Block] {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: source, options: options) else { return [.text(AttributedString(source))] }
        var leaves: [Leaf] = []
        for run in parsed.runs {
            let path = Array((run.presentationIntent?.components ?? []).reversed())
            var text = AttributedString(parsed[run.range])
            // a chat keeps the lines as they were written
            if let inline = run.inlinePresentationIntent, !inline.isDisjoint(with: [.softBreak, .lineBreak]) { text = AttributedString("\n") }
            text.presentationIntent = nil
            if let last = path.last, last.identity == leaves.last?.path.last?.identity {
                leaves[leaves.count - 1].text += text
            } else {
                leaves.append(Leaf(path: path, text: text))
            }
        }
        return blocks(leaves[...], depth: 0)
    }

    private static func blocks(_ leaves: ArraySlice<Leaf>, depth: Int) -> [Block] {
        var blocks: [Block] = []
        for group in groups(leaves, depth: depth) {
            let block = block(group, depth: depth)
            if case .text(let text) = block, case .text(let before) = blocks.last {
                blocks[blocks.count - 1] = .text(before + AttributedString("\n\n") + text)
            } else {
                blocks.append(block)
            }
        }
        return blocks
    }

    /// The leaves that share their holder at `depth`, together.
    private static func groups(_ leaves: ArraySlice<Leaf>, depth: Int) -> [ArraySlice<Leaf>] {
        var groups: [ArraySlice<Leaf>] = []
        for index in leaves.indices {
            let path = leaves[index].path
            if let last = groups.last, path.count > depth, last[last.startIndex].path.count > depth,
               last[last.startIndex].path[depth].identity == path[depth].identity {
                groups[groups.count - 1] = leaves[last.startIndex ... index]
            } else {
                groups.append(leaves[index ... index])
            }
        }
        return groups
    }

    private static func block(_ leaves: ArraySlice<Leaf>, depth: Int) -> Block {
        let first = leaves[leaves.startIndex]
        // raw HTML has no block of its own and is shown as it was written
        guard first.path.count > depth else { return .text(trimmed(first.text)) }
        switch first.path[depth].kind {
        case .header(let level): return .heading(first.text, level: level)
        case .codeBlock: return .code(String(trimmed(first.text).characters))
        case .thematicBreak: return .rule
        case .blockQuote: return .quote(blocks(leaves, depth: depth + 1))
        case .orderedList: return .list(items(leaves, depth: depth + 1, isOrdered: true))
        case .unorderedList: return .list(items(leaves, depth: depth + 1, isOrdered: false))
        case .table(let columns): return .table(table(leaves, depth: depth + 1, columns: columns))
        default: return .text(first.text)
        }
    }

    private static func items(_ leaves: ArraySlice<Leaf>, depth: Int, isOrdered: Bool) -> [Item] {
        groups(leaves, depth: depth).map { group in
            var marker = "•"
            let path = group[group.startIndex].path
            if isOrdered, path.count > depth, case .listItem(let ordinal) = path[depth].kind { marker = "\(ordinal)." }
            return Item(marker: marker, blocks: blocks(group, depth: depth + 1))
        }
    }

    /// Cells are placed by their position: the parser leaves out the empty ones, and rows of only those.
    private static func table(_ leaves: ArraySlice<Leaf>, depth: Int, columns: [PresentationIntent.TableColumn]) -> Table {
        let empty = [AttributedString](repeating: AttributedString(), count: columns.count)
        var header = empty
        var rows: [[AttributedString]] = []
        for leaf in leaves where leaf.path.count > depth + 1 {
            guard case .tableCell(let column) = leaf.path[depth + 1].kind, columns.indices.contains(column) else { continue }
            if case .tableRow(let row) = leaf.path[depth].kind, row > 0 {
                while rows.count < row { rows.append(empty) }
                rows[row - 1][column] = leaf.text
            } else {
                header[column] = leaf.text
            }
        }
        let alignments = columns.map { column -> Table.Alignment in
            switch column.alignment {
            case .center: .center
            case .right: .right
            default: .left
            }
        }
        return Table(columns: alignments, header: header, rows: rows)
    }

    private static func trimmed(_ text: AttributedString) -> AttributedString {
        var text = text
        while text.characters.last?.isNewline == true { text.characters.removeLast() }
        return text
    }
}
#endif
