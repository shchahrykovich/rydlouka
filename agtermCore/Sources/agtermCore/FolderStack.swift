import Foundation

/// FolderStack is what a page that shows a commit's files one under another reads at once, and what waits for a click.
public enum FolderStack {
    /// Wait is why a file shows no lines yet, with the number of its changed ones.
    public enum Wait: Equatable, Sendable {
        case deleted(Int?)
        case renamed
        case picture
        case large(Int)
        /// rest is a file after the ones that fill the page.
        case rest(Int?)

        /// isShowable is false for a file a click would bring no lines of.
        public var isShowable: Bool {
            switch self {
            case .deleted(let lines): lines ?? 0 > 0
            case .renamed, .picture: false
            case .large, .rest: true
            }
        }
    }

    static let maxFileLines = 1000
    static let maxLines = 4000
    static let maxFiles = 60
    /// maxBytes bounds the files' whole text, which a small change can have a lot of.
    public static let maxBytes = 4 << 20

    /// changedLines are how many a file changed, nil when git counted none. Another machine's counts may be any number.
    public static func changedLines(of file: FolderChange.File) -> Int? {
        guard file.added != nil || file.removed != nil else { return nil }
        return min(max(0, file.added ?? 0), 1 << 30) + min(max(0, file.removed ?? 0), 1 << 30)
    }

    /// waits are the files not read at once, by path; `asked` are those the user wants all the same.
    public static func waits(_ files: [FolderChange.File], asked: Set<String> = []) -> [String: Wait] {
        var waits: [String: Wait] = [:], lines = 0, count = 0
        for file in files where !asked.contains(file.path) {
            let own = changedLines(of: file)
            if file.mark == .deleted {
                waits[file.path] = .deleted(file.removed)
            } else if own == nil, LinkPolicy.imageExtensions.contains((file.path as NSString).pathExtension.lowercased()) {
                waits[file.path] = .picture
            } else if file.mark == .renamed, own == 0 {
                waits[file.path] = .renamed
            } else if let own, own > maxFileLines {
                waits[file.path] = .large(own)
            } else if count == maxFiles || lines + (own ?? 0) > maxLines {
                waits[file.path] = .rest(own)
            } else {
                count += 1
                lines += own ?? 0
            }
        }
        return waits
    }

    /// joined is the changes of several files as one diff, with the files of it each of them became: none for one without
    /// lines, two for a path that changed its type. No file has any when another machine sent a broken patch, which can hide
    /// the file behind it.
    public static func joined(_ changes: [FileChanges]) -> (diff: ReviewDiff, parts: [Range<Int>]) {
        var text = "", parts: [Range<Int>] = [], count = 0
        for change in changes {
            let own = change.diff?.files.count ?? 0
            parts.append(count..<count + own)
            count += own
            guard own > 0, let patch = change.patch else { continue }
            text += ReviewPatch.cleaned(patch)
            if !text.hasSuffix("\n") { text += "\n" }
        }
        let diff = ReviewDiff(ReviewPatch(text))
        guard diff.files.map(\.path) == changes.flatMap({ $0.diff?.files.map(\.path) ?? [] }) else {
            return (ReviewDiff(ReviewPatch("")), changes.map { _ in 0..<0 })
        }
        return (diff, parts)
    }
}
