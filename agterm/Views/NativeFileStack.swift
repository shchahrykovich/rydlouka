import Foundation
import agtermCore

/// NativeFileStack is a commit's files as a page shows them one under another, each folded or open under its header.
@MainActor
@Observable
final class NativeFileStack {
    struct Item: Identifiable {
        let file: FolderChange.File
        /// parts are the file's in the joined diff, none for one with no lines there.
        var parts: Range<Int> = 0..<0
        /// wait is why there are none yet, note what there is to say in their place.
        var wait: FolderStack.Wait?
        var note: String?
        var id: String { file.path }
    }

    private(set) var items: [Item]
    var folded: Set<String> = []
    /// current is the path of the file at the top of the view, or of the one the page went to until the next scroll.
    var current: String?
    /// loading are the files whose lines a click asked for.
    var loading: Set<String> = []
    /// asked are those files, with lines or without yet.
    @ObservationIgnored var asked: Set<String> = []
    /// arriving are the items of the text on its way, which replace those shown together with it.
    @ObservationIgnored var arriving: [Item]?
    /// opened are the unchanged lines the user opened, counted from the file's first one.
    @ObservationIgnored var opened: [String: IndexSet] = [:]
    /// gaps are the lines left out of each part of the diff.
    @ObservationIgnored var gaps: [[ReviewDiff.Gap]] = []
    /// folds leaves whole lines of the diff out, those of the folded files and of the gaps.
    @ObservationIgnored var folds = MarkdownFolds()
    /// held is a file to put back at its place, measured from the top of the view, once the text changed.
    @ObservationIgnored var held: (path: String, top: CGFloat)?

    /// reached is where the page went to a file, which near the end of the text cannot come to the top.
    @ObservationIgnored var reached: (path: String, y: CGFloat)?

    init(_ items: [Item]) { self.items = items }

    func index(of path: String?) -> Int? { path.flatMap { path in items.firstIndex { $0.file.path == path } } }

    func item(_ path: String) -> Item? { index(of: path).map { items[$0] } }

    var isAllFolded: Bool { items.allSatisfy { folded.contains($0.file.path) } }

    func isFolded(_ item: Item) -> Bool { folded.contains(item.file.path) }

    /// arrive takes the items that came with a new text.
    func arrive() {
        guard let arriving else { return }
        self.arriving = nil
        items = arriving
        loading = []
        let paths = Set(items.map(\.file.path))
        folded.formIntersection(paths)
    }

    /// lines are the file's in the joined diff.
    func lines(of item: Item, in diff: ReviewDiff) -> Range<Int> {
        guard let first = item.parts.first, let last = item.parts.last else { return 0..<0 }
        return diff.files[first].lines.lowerBound..<diff.files[last].lines.upperBound
    }

    /// shown are `rows` of the whole diff where the page shows them, nil in a folded file.
    func shown(_ rows: ClosedRange<Int>) -> ClosedRange<Int>? {
        folds.shown(rows.lowerBound..<rows.upperBound + 1).map { $0.lowerBound...$0.upperBound - 1 }
    }

    /// leaveOut works out what the page leaves out of `diff`.
    func leaveOut(of diff: ReviewDiff) {
        var hidden: [Range<Int>] = []
        gaps = Array(repeating: [], count: diff.files.count)
        for item in items {
            let own = lines(of: item, in: diff)
            if isFolded(item) {
                hidden.append(own)
                continue
            }
            let opened = opened[item.file.path].map { lines in IndexSet(lines.map { $0 + own.lowerBound }) } ?? IndexSet()
            for part in item.parts {
                gaps[part] = diff.gaps(in: part, whole: false, opened: opened)
                hidden += gaps[part].map(\.lines)
            }
        }
        folds = MarkdownFolds(hiding: hidden)
    }
}
