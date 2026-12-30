import AppKit

/// MarkdownTable is a markdown page's table. A column takes the width of its text, those with the most text share what is
/// left, and a table whose words do not fit scrolls sideways inside the page.
/// The layout never moves: the offset applies only to drawing and to points, since TextKit gives up on cells left of zero.
final class MarkdownTable: NSTextTable {
    private struct Plan {
        let edges: [CGFloat]
        /// gap is the space after a column's text; a column starts right at its edge.
        let gap: CGFloat
        let scrolls: Bool
    }

    var rows = 0
    private let zoom: CGFloat
    // each column's longest word, longest line and widest picture
    private var words: [CGFloat] = []
    private var lines: [CGFloat] = []
    private var pictures: [CGFloat] = []
    /// left and room are where the page last laid the table out and in what width.
    private(set) var left: CGFloat = 0
    private(set) var room: CGFloat = 0
    private var plans: [CGFloat: Plan?] = [:]
    private var scrolled: CGFloat = 0

    init(columns: Int, zoom: CGFloat) {
        self.zoom = zoom
        super.init()
        numberOfColumns = columns
        collapsesBorders = true
        hidesEmptyCells = false
    }

    required init?(coder: NSCoder) { nil }

    /// overflow is how much of the table is out of view on the page, 0 for one that fits.
    var overflow: CGFloat {
        guard let plan = plan(room), plan.scrolls, let end = plan.edges.last else { return 0 }
        return max(0, end + 1 - room)
    }

    var offset: CGFloat {
        get { min(scrolled, overflow) }
        set { scrolled = min(max(0, newValue), overflow) }
    }

    /// keepOffset takes over the place of the table this one replaces, before it is laid out.
    func keepOffset(of other: MarkdownTable) { scrolled = other.scrolled }

    /// barRoom is the room for the scroll bar, which the layout counts as part of the last row's cells.
    func barRoom(below cell: NSTextTableBlock) -> CGFloat { overflow > 0 && cell.startingRow == rows - 1 ? NativeTableBar.height : 0 }

    /// all are the tables of a markdown page's text, in text order.
    static func all(in text: NSAttributedString) -> [(table: MarkdownTable, range: NSRange)] {
        var found: [(table: MarkdownTable, range: NSRange)] = []
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let table = ((value as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock)?.table as? MarkdownTable else { return }
            if found.last?.table === table { found[found.count - 1].range.formUnion(range) } else { found.append((table, range)) }
        }
        return found
    }

    // MARK: Columns

    func measure(_ cell: NSAttributedString, column: Int) {
        if words.isEmpty {
            words = Array(repeating: 0, count: numberOfColumns)
            lines = words
            pictures = words
        }
        let text = cell.string as NSString, setter = CTTypesetterCreateWithAttributedString(cell)
        // a line's own width, since offsets inside one run backwards in Hebrew and Arabic
        func width(_ from: Int, _ to: Int) -> CGFloat {
            guard to > from else { return 0 }
            return ceil(CTLineGetTypographicBounds(CTTypesetterCreateLine(setter, CFRange(location: from, length: to - from)), nil, nil, nil))
        }
        let whole = CFRange(location: 0, length: text.length)
        let tokens = CFStringTokenizerCreate(nil, text, whole, kCFStringTokenizerUnitLineBreak, nil)
        var start = 0
        while !CFStringTokenizerAdvanceToNextToken(tokens).isEmpty {
            let token = CFStringTokenizerGetCurrentTokenRange(tokens), next = token.location + token.length
            let word = text.substring(with: NSRange(location: token.location, length: token.length))
            let end = next - word.reversed().prefix { $0.isWhitespace }.reduce(0) { $0 + String($1).utf16.count }
            words[column] = max(words[column], width(token.location, end))
            guard next == text.length || word.last?.isNewline == true else { continue }
            lines[column] = max(lines[column], width(start, end))
            start = next
        }
        cell.enumerateAttribute(.attachment, in: NSRange(location: 0, length: cell.length)) { value, _, _ in
            if let picture = (value as? NSTextAttachment)?.image { pictures[column] = max(pictures[column], picture.size.width) }
        }
    }

    // nil leaves the table to AppKit
    private func plan(_ room: CGFloat) -> Plan? {
        if let known = plans[room] { return known }
        let plan = columns(room)
        plans[room] = plan
        return plan
    }

    private func columns(_ room: CGFloat) -> Plan? {
        let count = CGFloat(numberOfColumns)
        guard !words.isEmpty, room > 0 else { return nil }
        // a word this long breaks, or one path would push the rest of the table out of view
        var words = words.map { min($0, room / 2) }
        // appKit gives every column the same whole number of points
        let equal = floor(room / count) - 14 * zoom - 1
        // a picture shrinks with its column, so it is shown no narrower than equal columns would show it
        words = zip(words, pictures).map { max($0, min($1, equal)) }
        let lines = zip(lines, pictures).map { max($0, $1) }
        func edges(_ widths: [CGFloat], _ gap: CGFloat) -> [CGFloat] {
            widths.reduce(into: [0]) { $0.append($0[$0.count - 1] + floor($1) + ceil(gap) + 1) }
        }
        let least = words.reduce(0, +)
        for gap in [14 * zoom, 7 * zoom] {
            let free = room - 1 - count * (ceil(gap) + 1) - least
            guard free >= 0 else { continue }
            let widths = Self.fill(words, up: lines, with: free), rest = max(0, free + least - widths.reduce(0, +)) / count
            return Plan(edges: edges(widths.map { $0 + rest }, gap), gap: gap, scrolls: false)
        }
        // a column of text wraps where it still reads well
        let widest = min(320 * zoom, room - 24 * zoom)
        return Plan(edges: edges(zip(words, lines).map { max($0, min($1, widest)) }, 14 * zoom), gap: 14 * zoom, scrolls: true)
    }

    // the narrowest columns grow first, so a short column never wraps for the sake of a long one
    private static func fill(_ words: [CGFloat], up lines: [CGFloat], with free: CGFloat) -> [CGFloat] {
        var widths = words, free = free
        while free >= 1 {
            let short = widths.indices.filter { widths[$0] + 0.5 < lines[$0] }
            guard let least = short.map({ widths[$0] }).min() else { break }
            let growing = short.filter { widths[$0] < least + 0.5 }
            let next = min(growing.map { lines[$0] }.min() ?? least, short.map { widths[$0] }.filter { $0 >= least + 0.5 }.min() ?? .infinity)
            let step = min(next - least, free / CGFloat(growing.count))
            for column in growing { widths[column] += step }
            free -= step * CGFloat(growing.count)
        }
        return widths
    }

    // MARK: Layout

    private var indent: CGFloat { width(for: .margin, edge: .minX) }

    // only a container that takes cells past its width can hold a table that scrolls: in any other TextKit would try forever
    private func plan(_ rect: NSRect, in container: NSTextContainer) -> Plan? {
        let own = container as? NativeTableContainer
        // a table in a list is indented by a margin of its own
        let room = rect.width - indent
        if own?.isPage == true { (left, self.room) = (rect.minX + indent, room) }
        guard let plan = plan(room), !plan.scrolls || own != nil else { return nil }
        return plan
    }

    override func rect(for block: NSTextTableBlock, layoutAt point: NSPoint, in rect: NSRect, textContainer: NSTextContainer,
                       characterRange: NSRange) -> NSRect {
        let plan = plan(rect, in: textContainer)
        var cell = super.rect(for: block, layoutAt: point, in: rect, textContainer: textContainer, characterRange: characterRange)
        guard let plan else { return cell }
        let column = block.startingColumn
        cell.origin.x = rect.minX + indent + plan.edges[column]
        cell.size.width = plan.edges[column + 1] - plan.edges[column] - plan.gap - 1
        return cell
    }

    override func boundsRect(for block: NSTextTableBlock, contentRect: NSRect, in rect: NSRect, textContainer: NSTextContainer,
                             characterRange: NSRange) -> NSRect {
        let plan = plan(rect, in: textContainer)
        var cell = super.boundsRect(for: block, contentRect: contentRect, in: rect, textContainer: textContainer, characterRange: characterRange)
        guard let plan else { return cell }
        cell.origin.x = rect.minX + indent + plan.edges[block.startingColumn] + 0.5
        cell.size.width = plan.edges[block.startingColumn + 1] - plan.edges[block.startingColumn]
        if plan.scrolls, block.startingRow == rows - 1 {
            // measured from the text: the height above already has the room its neighbors asked for
            let bottom = contentRect.maxY + block.width(for: .padding, edge: .maxY) + 0.5 + NativeTableBar.height
            cell.size.height = max(cell.height, bottom - cell.minY)
        }
        return cell
    }

    // appKit's own drawing throws for a table inside a quote, and measures the row again for every cell, too slow to scroll
    override func drawBackground(for block: NSTextTableBlock, withFrame frame: NSRect, in _: NSView, characterRange _: NSRange,
                                 layoutManager _: NSLayoutManager) {
        guard let context = NSGraphicsContext.current else { return }
        var frame = frame
        frame.size.height -= barRoom(below: block)
        let start = plan(room)?.edges[block.startingColumn] ?? 0
        let shown = NSRect(x: frame.minX - start - 0.5, y: frame.minY - 0.5, width: room, height: frame.height + 1)
        let cell = frame.offsetBy(dx: -offset, dy: 0)
        guard overflow == 0 || cell.intersects(shown) else { return }
        context.saveGraphicsState()
        if overflow > 0 { shown.clip() }
        if let color = block.backgroundColor {
            color.setFill()
            cell.insetBy(dx: 0.5, dy: 0.5).fill(using: .sourceOver)
        }
        // a row has a line below it and no grid, as `page.css` draws it
        block.borderColor(for: .maxY)?.setFill()
        NSRect(x: cell.minX - 0.5, y: cell.maxY - 0.5, width: cell.width, height: 1).fill(using: .sourceOver)
        context.restoreGraphicsState()
    }
}

/// NativeTableContainer takes cells past its width, for a table that scrolls.
final class NativeTableContainer: NSTextContainer {
    /// isPage is false for a container that only measures a text, which must leave the tables on the page alone.
    let isPage: Bool

    init(size: NSSize, isPage: Bool) {
        self.isPage = isPage
        super.init(size: size)
        lineFragmentPadding = 0
    }

    required init(coder: NSCoder) { fatalError("not in a nib") }

    override func lineFragmentRect(forProposedRect proposed: NSRect, at index: Int, writingDirection: NSWritingDirection,
                                   remaining: UnsafeMutablePointer<NSRect>?) -> NSRect {
        guard proposed.maxX > size.width, let text = layoutManager?.textStorage, index < text.length,
              let style = text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
              (style.textBlocks.last as? NSTextTableBlock)?.table is MarkdownTable else {
            return super.lineFragmentRect(forProposedRect: proposed, at: index, writingDirection: writingDirection, remaining: remaining)
        }
        remaining?.pointee = .zero
        return proposed
    }
}
