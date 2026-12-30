import AppKit
import SwiftUI
import agtermCore

/// NativeStackLayout draws a commit's files as cards in one text: it keeps room between their lines for the headers and for
/// the rows in place of unchanged lines, and leaves the header of the file in view at the top.
@MainActor
final class NativeStackLayout: NSObject, NativeTextRooms {
    static let header: CGFloat = 32
    static let note: CGFloat = 40
    static let space: CGFloat = 12
    static let corner: CGFloat = 7

    private enum Block {
        case space
        case header(Int, height: CGFloat)
        case strip(NativeReviewLayout.Strip)
    }

    /// Room is what goes under shown line `line`, or with -1 above the first one.
    private struct Room {
        let line: Int
        var blocks: [Block] = []
        var height: CGFloat = 0
    }

    private struct Rooms {
        var rooms: [Room] = []
        /// index finds a room by its line, homes the one with each file's header and how far down it is there.
        var index: [Int: Int] = [:]
        var homes: [(room: Int, top: CGFloat)] = []
    }

    private unowned let view: NativeTextView
    private let stack: NativeFileStack
    private let header: (String) -> FilesStackHeader
    private let chrome = NativeStackChrome()
    private let edge = NSBox()
    private var shown = Rooms()
    private var next: Rooms?
    private var headers: [String: NSHostingView<FilesStackHeader>] = [:]
    private var placing = false

    init(view: NativeTextView, stack: NativeFileStack, header: @escaping (String) -> FilesStackHeader) {
        self.view = view
        self.stack = stack
        self.header = header
        super.init()
        view.body.layoutManager?.delegate = self
        chrome.page = view
        edge.boxType = .custom
        edge.borderWidth = 0
        if let scroll = view.body.enclosingScrollView {
            // below the scroll bar, which the headers over the whole page would cover
            scroll.addSubview(edge, positioned: .below, relativeTo: scroll.verticalScroller)
            view.addSubview(chrome, positioned: .above, relativeTo: view.subviews.last { $0 is NativeTextGutter } ?? scroll)
        }
    }

    // MARK: Rooms

    /// prepare works out the rooms for the text about to be shown, which `clear` puts in place together with it.
    func prepare(_ diff: ReviewDiff) {
        var next = Rooms(rooms: [Room(line: -1)], index: [-1: 0])
        func add(_ block: Block, under line: Int) {
            if next.rooms[next.rooms.count - 1].line != line {
                next.index[line] = next.rooms.count
                next.rooms.append(Room(line: line))
            }
            let room = next.rooms.count - 1
            if case .header = block { next.homes.append((room, next.rooms[room].height)) }
            next.rooms[room].blocks.append(block)
            next.rooms[room].height += height(of: block)
        }
        var last = -1
        for (index, item) in stack.items.enumerated() {
            if index > 0 { add(.space, under: last) }
            let isFolded = stack.isFolded(item)
            add(.header(index, height: Self.header + (isFolded || FilesStackHeader.note(of: item) == nil ? 0 : Self.note)), under: last)
            guard !isFolded else { continue }
            for part in item.parts {
                let lines = diff.files[part].lines, gaps = stack.gaps[part]
                for gap in gaps {
                    let line = gap.after.flatMap { stack.folds.shown($0) } ?? last
                    add(.strip(.init(gap, below: line)), under: line)
                    last = line
                }
                // the last line shown, when no gap follows it
                if let end = lines.last, let line = stack.folds.shown(end) { last = line }
            }
        }
        self.next = next
    }

    private func height(of block: Block) -> CGFloat {
        switch block {
        case .space: Self.space
        case .header(_, let height): height
        case .strip: view.theme.lineHeight
        }
    }

    var lines: [Int] { shown.rooms.map(\.line).filter { $0 >= 0 } }
    var margin: CGFloat { Self.space }
    var pinned: CGFloat { Self.header }
    var headingRow: (text: String, frame: NSRect)? { nil }

    func gap(below line: Int) -> CGFloat { shown.index[line].map { shown.rooms[$0].height } ?? 0 }
    func spacing(below line: Int) -> CGFloat { gap(below: line) }
    func height(at _: CGFloat) -> CGFloat { shown.rooms.reduce(0) { $0 + $1.height } }

    func clear() {
        shown = next ?? Rooms()
        next = nil
    }

    func textChanged() { view.body.setRoom(top: shown.rooms.first?.height ?? 0, bottom: 0) }

    // MARK: Places

    private func top(of room: Room) -> CGFloat { room.line < 0 ? view.body.margin : view.rowBottom(room.line) }

    /// top is where the card of file `index` starts in the text view.
    func top(of index: Int) -> CGFloat? {
        guard shown.homes.indices.contains(index) else { return nil }
        let home = shown.homes[index]
        return top(of: shown.rooms[home.room]) + home.top
    }

    /// settle has the text around the header of file `index` laid out, so its place is the one drawing uses.
    func settle(_ index: Int) {
        guard shown.homes.indices.contains(index) else { return }
        let line = shown.rooms[shown.homes[index].room].line
        if line >= 0 { view.settle(line) }
    }

    /// visible are the files with a part of their card in the view: where it starts and ends, nil below the view.
    private func visible() -> [(index: Int, top: CGFloat, bottom: CGFloat?)] {
        guard !shown.homes.isEmpty else { return [] }
        let area = view.visibleArea, first = view.edgeLine, last = view.bottomLine
        func line(_ index: Int) -> Int { shown.rooms[shown.homes[index].room].line }
        var low = 0, high = shown.homes.count
        while low < high {
            let middle = (low + high) / 2
            if line(middle) <= first { low = middle + 1 } else { high = middle }
        }
        var index = max(0, low - 1)
        while index > 0, let top = top(of: index), top > area.minY { index -= 1 }
        var found: [(index: Int, top: CGFloat, bottom: CGFloat?)] = []
        while index < shown.homes.count, let top = top(of: index), top < area.maxY || found.isEmpty {
            // the place of a line far below is only an estimate
            let bottom: CGFloat? = if index + 1 < shown.homes.count {
                line(index + 1) <= last ? self.top(of: index + 1).map { $0 - Self.space } : nil
            } else {
                last >= view.lines.lineCount - 1 ? end : nil
            }
            found.append((index, top, bottom))
            guard bottom != nil else { break }
            index += 1
        }
        return found
    }

    // the end of the last card
    private var end: CGFloat {
        guard let room = shown.rooms.last else { return 0 }
        let last = view.lines.lineCount - 1
        return room.line >= last || view.body.string.isEmpty ? top(of: room) + room.height : view.rowBottom(last)
    }

    func fit() {
        guard let scroll = view.body.enclosingScrollView else { return }
        let clip = scroll.contentView.frame
        chrome.frame = NSRect(x: 0, y: 0, width: max(0, scroll.frame.minX + clip.maxX - Self.space), height: view.bounds.height)
        edge.frame = NSRect(x: clip.maxX - Self.space, y: clip.minY, width: Self.space, height: clip.height)
        place()
    }

    func place() {
        guard !placing, chrome.frame.width > 0 else { return }
        placing = true
        defer { placing = false }
        edge.fillColor = view.theme.backgroundColor
        let area = view.visibleArea, files = visible(), width = chrome.bounds.width - Self.space
        var cards: [NativeStackChrome.Card] = [], used: Set<String> = []
        for file in files {
            let item = stack.items[file.index], path = item.file.path
            let hasNote = !stack.isFolded(item) && FilesStackHeader.note(of: item) != nil
            let top = file.top - area.minY, bottom = file.bottom.map { $0 - area.minY } ?? area.height + 2 * Self.corner
            let height = Self.header + (hasNote ? Self.note : 0), y = max(top, min(0, bottom - height))
            guard bottom > 0 else { continue }
            cards.append(.init(frame: NSRect(x: Self.space, y: top, width: width, height: bottom - top),
                               header: NSRect(x: Self.space, y: y, width: width, height: Self.header), noteHeight: hasNote ? Self.note : 0,
                               isAlone: abs(bottom - top - height) < 1))
            used.insert(path)
            let host = headers[path] ?? {
                let host = NSHostingView(rootView: header(path))
                host.sizingOptions = []
                headers[path] = host
                chrome.addSubview(host)
                return host
            }()
            let frame = NSRect(x: Self.space, y: y, width: width, height: height)
            if host.frame != frame { host.frame = frame }
        }
        for path in headers.keys where !used.contains(path) { headers.removeValue(forKey: path)?.removeFromSuperview() }
        if cards != chrome.cards { chrome.cards = cards }
        if let reached = stack.reached, abs(reached.y - area.minY) > 1 || stack.item(reached.path) == nil { stack.reached = nil }
        let current = stack.reached?.path ?? files.first { $0.bottom.map { $0 > area.minY } ?? true }.map { stack.items[$0.index].file.path }
        guard let current, current != stack.current else { return }
        // out of a layout pass, where a change the bar and the list hear is refused
        DispatchQueue.main.async { [weak stack] in if stack?.item(current) != nil { stack?.current = current } }
    }

    // MARK: Drawing

    func frames(in rect: NSRect) -> [NSRect] { strips(in: rect).map(\.frame) }

    func strips(in rect: NSRect) -> [(strip: NativeReviewLayout.Strip, frame: NSRect)] {
        guard !shown.rooms.isEmpty else { return [] }
        let first = view.edgeLine - 1, last = view.bottomLine, area = view.visibleArea
        var found: [(strip: NativeReviewLayout.Strip, frame: NSRect)] = []
        for room in shown.rooms where room.line < 0 || (first...max(first, last)).contains(room.line) {
            var y = top(of: room)
            for block in room.blocks {
                let height = height(of: block)
                if case .strip(let strip) = block {
                    let frame = NSRect(x: area.minX, y: y, width: area.width, height: height)
                    if frame.intersects(rect) { found.append((strip, frame)) }
                }
                y += height
            }
        }
        return found
    }

    func close() {
        chrome.removeFromSuperview()
        edge.removeFromSuperview()
        headers = [:]
        view.body.layoutManager?.delegate = nil
    }
}

extension NativeStackLayout: @preconcurrency NSLayoutManagerDelegate {
    func layoutManager(_ layout: NSLayoutManager, paragraphSpacingAfterGlyphAt glyph: Int,
                       withProposedLineFragmentRect _: NSRect) -> CGFloat {
        gap(below: view.line(at: layout.characterIndexForGlyph(at: glyph)))
    }
}

/// NativeStackChrome is what lies over the text of a stack: the ground around the cards, their borders and headers. Only a
/// header takes the pointer.
final class NativeStackChrome: NSView {
    struct Card: Equatable {
        let frame: NSRect
        let header: NSRect
        let noteHeight: CGFloat
        /// isAlone is a card of nothing but its header.
        let isAlone: Bool
    }

    weak var page: NativeTextView?
    var cards: [Card] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    // a header lies beside the scroll view, so the wheel over it has to be passed on
    override func scrollWheel(with event: NSEvent) { page?.body.enclosingScrollView?.scrollWheel(with: event) }

    override func draw(_: NSRect) {
        guard let theme = page?.theme else { return }
        func outline(_ card: Card, inset: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: card.frame.insetBy(dx: inset, dy: inset), xRadius: NativeStackLayout.corner, yRadius: NativeStackLayout.corner)
        }
        let ground = NSBezierPath(rect: bounds)
        for card in cards { ground.append(outline(card, inset: 0)) }
        ground.windingRule = .evenOdd
        theme.backgroundColor.setFill()
        ground.fill()
        for card in cards {
            NSGraphicsContext.saveGraphicsState()
            outline(card, inset: 0).addClip()
            var all = card.header
            all.size.height += card.noteHeight
            theme.backgroundColor.setFill()
            all.fill()
            theme.foreground.nsColor(alpha: 0.08).setFill()
            card.header.fill()
            if !card.isAlone || card.noteHeight > 0 {
                theme.ruleColor.setFill()
                NSRect(x: card.header.minX, y: card.header.maxY - 1, width: card.header.width, height: 1).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            theme.foreground.nsColor(alpha: 0.2).setStroke()
            let border = outline(card, inset: 0.5)
            border.lineWidth = 1
            border.stroke()
        }
    }
}
