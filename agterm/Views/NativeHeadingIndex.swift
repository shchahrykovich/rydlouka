import AppKit
import SwiftUI
import agtermCore

/// NativeHeadingIndex is the row of marks in the right margin of a markdown page, one per heading and the one in view lit.
/// The pointer on it opens the list of the headings, and a click there goes to one.
@MainActor
final class NativeHeadingIndex: NSView {
    struct Heading {
        let level: Int
        let text: String
        /// indent is the room before the title in the list.
        var indent: CGFloat { CGFloat(min(max(level, 1), 3) - 1) * 10 }
        fileprivate var mark: CGFloat { [16, 12, 9, 7][min(max(level, 1), 4) - 1] }
    }

    /// room is the margin beside the text the marks need; a narrower page has none.
    static let room: CGFloat = 36
    /// beside keeps the marks clear of an overlay scroll bar.
    static let beside: CGFloat = 8
    private static let padding: CGFloat = 6, step: CGFloat = 6
    private static let listWidth: ClosedRange<CGFloat> = 180...420

    private weak var page: NativeTextPage?
    var headings: [Heading] = [] {
        didSet {
            current = nil
            place()
        }
    }
    /// current is the heading the page's bar names.
    var current: Int? { didSet { if current != oldValue { refresh() } } }
    private var list: NSHostingView<HeadingList>?
    private var isOpen: Bool { list != nil }

    init(page: NativeTextPage) {
        self.page = page
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        // the bar's list offers the same headings to VoiceOver
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// size is what the marks or the open list take on a page with `room` below the index's top.
    func size(in room: NSSize) -> NSSize {
        let most = (room.height * 0.8).rounded(), count = CGFloat(headings.count)
        guard isOpen else { return NSSize(width: Self.room - Self.beside, height: min(most, count * Self.step + 2 * Self.padding)) }
        let titles = headings.map { ($0.text as NSString).size(withAttributes: [.font: HeadingList.font]).width + $0.indent }
        let width = min(max((titles.max() ?? 0) + HeadingList.beside, Self.listWidth.lowerBound), Self.listWidth.upperBound, room.width)
        return NSSize(width: width.rounded(.up), height: min(most, count * HeadingList.rowHeight + 2 * HeadingList.padding))
    }

    /// refresh draws the marks, or the open list, again.
    func refresh() {
        needsDisplay = true
        if let list, let content { list.rootView = content }
    }

    func close() {
        guard let list else { return }
        list.removeFromSuperview()
        self.list = nil
        place()
    }

    private func place() { (superview as? NativeTextView)?.placeIndex() }

    private func open() {
        guard !isOpen, let content else { return }
        let list = NSHostingView(rootView: content)
        list.sizingOptions = []
        list.autoresizingMask = [.width, .height]
        list.frame = bounds
        self.list = list
        addSubview(list)
        place()
    }

    private var content: HeadingList? {
        guard let bar = page?.bar else { return nil }
        return HeadingList(headings: headings, current: current, foreground: bar.foreground, background: bar.background, rule: bar.rule,
                           accent: bar.accent) { [weak self] heading in
            self?.close()
            self?.page?.pickHeading(heading)
        }
    }

    override func draw(_: NSRect) {
        guard !isOpen, let theme = page?.theme, !headings.isEmpty else { return }
        // a long document's marks close up, so the last one is never cut off
        let step = min(Self.step, (bounds.height - 2 * Self.padding) / CGFloat(headings.count))
        func mark(_ index: Int, _ color: NSColor) {
            let width = headings[index].mark
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.maxX - 4 - width, y: Self.padding + CGFloat(index) * step + 2, width: width, height: 2),
                         xRadius: 1, yRadius: 1).fill()
        }
        for index in headings.indices where index != current { mark(index, theme.faintColor) }
        if let current, headings.indices.contains(current) { mark(current, theme.textColor) }
    }

    override func mouseEntered(with event: NSEvent) {
        guard let under = enclosingPage?.viewUnderPointer(at: event.locationInWindow), under.isDescendant(of: self) else { return }
        open()
    }

    override func mouseExited(with _: NSEvent) { close() }

    override func mouseDown(with event: NSEvent) { if isOpen { super.mouseDown(with: event) } else { open() } }

    // the page's scroll view is a sibling, so nothing would scroll with the pointer on the marks
    override func scrollWheel(with event: NSEvent) {
        if !isOpen { enclosingPage?.body.enclosingScrollView?.scrollWheel(with: event) }
    }

    // a window that stops being key sends no exit
    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(resigned), name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    @objc private func resigned() { close() }
}

private struct HeadingList: View {
    static let font = NSFont.systemFont(ofSize: 12)
    static let rowHeight: CGFloat = 22
    static let padding: CGFloat = 6
    /// beside is what a row holds beside its title and indent.
    static let beside: CGFloat = 2 * (padding + 8)

    let headings: [NativeHeadingIndex.Heading]
    let current: Int?
    let foreground: Color
    let background: Color
    let rule: Color
    let accent: Color
    let pick: (Int) -> Void
    @State private var hovered: Int?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(headings.indices, id: \.self) { row($0).id($0) }
                }
            }
            .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
        }
        .padding(Self.padding)
        .background { RoundedRectangle(cornerRadius: 8).fill(background).shadow(radius: 8) }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(rule, lineWidth: 1))
        .accessibilityHidden(true)
    }

    private func row(_ index: Int) -> some View {
        let isCurrent = index == current
        return Button { pick(index) } label: {
            Text(headings[index].text)
                .font(Font(Self.font))
                .lineLimit(1)
                .foregroundStyle(foreground.opacity(isCurrent ? 1 : 0.7))
                .padding(.leading, 8 + headings[index].indent)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
                .background(isCurrent ? accent.opacity(0.38) : hovered == index ? foreground.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .onHover { hovered = $0 ? index : hovered == index ? nil : hovered }
    }
}

extension NativeTextView {
    /// placeIndex puts the index at the top of the right margin, under Find while it shows.
    func placeIndex() {
        guard let index, let scroll = body.enclosingScrollView else { return }
        index.isHidden = index.headings.count < 2 || body.textContainerInset.width < NativeHeadingIndex.room
        if index.isHidden { return index.close() }
        let top = body.textContainerInset.height - 28 * theme.zoom + 8, right = scroll.frame.minX + scroll.contentView.frame.maxX - NativeHeadingIndex.beside
        let size = index.size(in: NSSize(width: right - scroll.frame.minX - NativeHeadingIndex.beside, height: bounds.height - top))
        index.frame = NSRect(x: right - size.width, y: bounds.height - top - size.height, width: size.width, height: size.height)
        index.refresh()
    }

    /// firstIndex is the first of `count` ordered places whose top is below `y`, a position on line `near` at the view's
    /// top. Lines decide, and only a place on that line or next to it is measured: a position lays its row out, seconds
    /// for a whole long page.
    func firstIndex(of count: Int, below y: CGFloat, near: Int, line: (Int) -> Int, top: (Int) -> CGFloat) -> Int? {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2, at = line(mid)
            if abs(at - near) <= 1 ? top(mid) > y : at > near { high = mid } else { low = mid + 1 }
        }
        return low < count ? low : nil
    }
}

extension NativeTextPage {
    /// installHeadings makes a markdown page's headings its files, known once its document is laid out; a page with none
    /// clears the report.
    func installHeadings(_ document: NativeTextDocument) {
        guard let headings = document.markdown?.headings else { return }
        sections = headings.map { DiffSection(path: $0.text, line: document.lines.line(at: $0.location)) }
        textView.index?.headings = headings.map { NativeHeadingIndex.Heading(level: $0.level, text: $0.text) }
        guard !headings.isEmpty else { return sink?.setTextFilesReport(id, files: nil) ?? () }
        trackFile()
    }

    func pickHeading(_ heading: Int) {
        guard sections?.indices.contains(heading) == true else { return }
        closeFiles(refocus: false)
        taken?()
        textView.window?.makeFirstResponder(focusView)
        go(to: heading)
    }
}
