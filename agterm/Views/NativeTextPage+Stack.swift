import AppKit
import agtermCore

// MARK: - a commit's files one under another

/// The document holds every line of the files a stack has read, and the view those around the changes, so Find and the steps
/// count over the whole diff and open what they need.
extension NativeTextPage {
    private var stackLayout: NativeStackLayout? { textView.cards as? NativeStackLayout }

    /// shownChange is the current change where the view shows it.
    var shownChange: ClosedRange<Int>? {
        change.flatMap { blocks.indices.contains($0) ? blocks[$0] : nil }.flatMap { stack == nil ? $0 : stack?.shown($0) }
    }

    /// lay makes the page a stack's.
    func lay(_ stack: NativeFileStack, header: @escaping (String) -> FilesStackHeader) {
        self.stack = stack
        textView.cards?.close()
        textView.cards = NativeStackLayout(view: textView, stack: stack, header: header)
        textView.body.onStrip = { [weak self] in self?.openStrip($0) }
    }

    func show(_ stack: NativeFileStack, _ document: NativeTextDocument, _ diff: ReviewDiff, rendered: NSAttributedString, place: NativeTextView.Place) {
        painted = rendered
        // a newer text may have more or fewer lines above the ones in view
        if shown?.load != documentLoad, stack.held == nil, let current = stack.current { hold(current, of: stack) }
        if shown?.load != documentLoad { stack.arrive() }
        stack.leaveOut(of: diff)
        let starts = document.lines.starts, folded = stack.folds
        folds = MarkdownFolds(hiding: folded.hidden.map { starts[$0.lowerBound]..<starts[$0.upperBound] })
        folding = true
        stackLayout?.prepare(diff)
        textView.largestNumber = document.places?.largestLine
        textView.sides = { line in
            let line = folded.full(line)
            guard diff.layout.rows.indices.contains(line) else { return nil }
            let numbers = diff.numbers(of: line)
            return (numbers.old, numbers.new, diff.layout.rows[line].kind)
        }
        let text = visible(0..<(document.plain as NSString).length)
        let bands = document.bands(theme).compactMap { rows, color in stack.shown(rows).map { ($0, color) } }
        textView.show(.init(text: text, lines: TextLineIndex(text.string as NSString), records: nil, bands: bands, target: nil, isTable: false), place: place)
        folding = false
        if let held = stack.held {
            stack.held = nil
            put(held.path, at: held.top, in: stack)
        }
        stackLayout?.place()
    }

    /// hold keeps the header of the file at `path` where it is over the next change of the text.
    private func hold(_ path: String, of stack: NativeFileStack, pinned: Bool = false) {
        guard let index = stack.index(of: path), let top = stackLayout?.top(of: index) else { return }
        let from = top - textView.visibleArea.minY
        stack.held = (path, pinned ? max(0, from) : from)
    }

    private func put(_ path: String, at top: CGFloat, in stack: NativeFileStack) {
        guard let index = stack.index(of: path), let layout = stackLayout else { return }
        textView.layoutSubtreeIfNeeded()
        layout.settle(index)
        // the first scroll lays out what it shows, which can move the header it went to
        for _ in 0..<2 { layout.top(of: index).map { textView.scroll(toY: $0 - top) } }
        if top == 0 { stack.reached = (path, textView.visibleArea.minY) }
    }

    private func redraw(_ stack: NativeFileStack) {
        guard let shown, let painted, let diff = shown.document.changes else { return }
        show(stack, shown.document, diff, rendered: painted, place: .keep)
        textView.setChange(shownChange)
        paintMatches()
    }

    /// fold closes or opens the file at `path` under its header, which stays under the pointer.
    func fold(_ path: String) {
        guard let stack else { return }
        hold(path, of: stack, pinned: true)
        stack.folded.formSymmetricDifference([path])
        redraw(stack)
    }

    func foldAll(_ folds: Bool) {
        guard let stack else { return }
        if let current = stack.current { hold(current, of: stack, pinned: true) }
        stack.folded = folds ? Set(stack.items.map(\.file.path)) : []
        redraw(stack)
    }

    /// go(toFile:) puts the file at `path` at the top of the view, open.
    func go(toFile path: String) {
        guard let stack, stack.item(path) != nil else { return }
        if stack.folded.remove(path) != nil {
            stack.held = (path, 0)
            redraw(stack)
        } else {
            put(path, at: 0, in: stack)
            stackLayout?.place()
        }
        // the next step goes on from here
        change = nil
        textView.setChange(nil)
        paintBar()
    }

    private func openStrip(_ strip: NativeReviewLayout.Strip) {
        guard let stack, let gap = stack.gaps.joined().first(where: { !$0.lines.isEmpty && $0.lines.lowerBound == strip.from }) else { return }
        open(gap.lines.lowerBound...gap.lines.upperBound - 1, in: stack)
    }

    /// open shows `lines` of the whole diff: their file, and the unchanged ones around them that are left out.
    func open(_ lines: ClosedRange<Int>, in stack: NativeFileStack) {
        guard let diff = shown?.document.changes,
              let item = stack.items.first(where: { stack.lines(of: $0, in: diff).contains(lines.lowerBound) }) else { return }
        let path = item.file.path, first = stack.lines(of: item, in: diff).lowerBound, wasFolded = stack.folded.remove(path) != nil
        if wasFolded { stack.leaveOut(of: diff) }
        let gaps = item.parts.flatMap { stack.gaps[$0] }.filter { $0.lines.overlaps(lines) }
        for gap in gaps { stack.opened[path, default: IndexSet()].insert(integersIn: gap.lines.lowerBound - first..<gap.lines.upperBound - first) }
        if wasFolded || !gaps.isEmpty { redraw(stack) }
    }

    /// step goes to the next or previous change of any file: on from the current one while it is in view, from the view's top
    /// otherwise.
    func step(_ stack: NativeFileStack, forward: Bool) {
        let blocks = blocks, area = textView.visibleArea
        guard !blocks.isEmpty else { return }
        let isInView = shownChange.map { rows in textView.pieces(rows).contains { $0.upperBound > area.minY && $0.lowerBound < area.maxY } } == true
        let next: Int
        if isInView, let change {
            next = (change + (forward ? 1 : blocks.count - 1)) % blocks.count
        } else {
            let top = stack.folds.full(textView.topLine), below = blocks.firstIndex { $0.lowerBound >= top } ?? blocks.count
            next = (forward ? below : below + blocks.count - 1) % blocks.count
        }
        open(blocks[next], in: stack)
        change = next
        guard let rows = shownChange else { return }
        textView.setChange(rows)
        textView.settle(rows.lowerBound)
        let top = textView.rowTop(rows.lowerBound), height = textView.visibleArea.height
        if top < textView.visibleArea.minY + NativeStackLayout.header || textView.rowBottom(rows.upperBound) > textView.visibleArea.maxY {
            textView.scroll(toY: top - height / 3)
        }
        if let diff = shown?.document.changes, let item = stack.items.first(where: { stack.lines(of: $0, in: diff).overlaps(blocks[next]) }) {
            stack.reached = (item.file.path, textView.visibleArea.minY)
            stackLayout?.place()
        }
        paintBar()
        reportChanges()
    }
}
