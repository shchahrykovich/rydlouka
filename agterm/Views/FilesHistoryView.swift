import agtermCore
import SwiftUI

/// FilesHistoryList stands in the place of the tree: the commits under their filter field, by day, with the lines between
/// them beside it.
struct FilesHistoryList: View {
    let model: FilesModel
    @State private var hovered: String?
    private let rows = ListRows.shared

    private var history: FilesHistory { model.history }

    var body: some View {
        VStack(spacing: 0) {
            FilesFilter(model: model, prompt: "Filter commits", text: history.scope.filter,
                        change: { model.page?.filterHistory($0) }, move: { step, _ in model.page?.move(byCommits: step) })
                .padding(6)
                .accessibilityIdentifier("files.history.filter")
            if let file = history.scope.file { limited(to: file) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let found = history.found {
                            if history.scope.filter.isEmpty { uncommitted(found.changed) }
                            ForEach(history.lines) { line in
                                if let day = line.day { header(day, line) }
                                row(line)
                            }
                            if found.hasMore {
                                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8)
                                    .onAppear { model.page?.readMore() }
                                    .id("more \(found.commits.count)")
                            }
                            if found.commits.isEmpty { note(history.scope.filter.isEmpty ? "No commits yet" : "No commits match") }
                        } else {
                            note(history.problem ?? "Reading the history…")
                        }
                    }
                    .padding(.bottom, 6)
                }
                .onChange(of: history.scrollRequest) { if let picked = history.picked { proxy.scrollTo(picked) } }
            }
            if history.found != nil, let problem = history.problem {
                Text(problem)
                    .font(.system(size: rows.small))
                    .foregroundStyle(model.foreground.opacity(0.6))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(model.rule).frame(height: 1) }
            }
        }
        .accessibilityIdentifier("files.history.list")
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(model.foreground.opacity(0.6)).padding(10)
    }

    // the way back to the folder's commits stays in sight
    private func limited(to file: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "doc").font(.system(size: 11))
            Text(verbatim: FileTree.shown((file as NSString).lastPathComponent)).fontWeight(.semibold).layoutPriority(1)
            Text(verbatim: FileTree.shown((file as NSString).deletingLastPathComponent)).foregroundStyle(model.foreground.opacity(0.7)).truncationMode(.head)
            Button { model.page?.showHistory(of: nil) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 16, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .pointer(.pointingHand)
            .toolTip("Show the history of the whole folder", isShown: model.toolTipsShown)
            .accessibilityLabel("Show the history of the whole folder")
        }
        .lineLimit(1)
        .padding(.leading, 8).padding(.trailing, 4)
        .frame(height: rows.height)
        .background(model.accent.opacity(0.26), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 6).padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("files.history.file")
    }

    private func header(_ day: String, _ line: FilesHistory.Line) -> some View {
        HStack(spacing: 0) {
            if let graph = line.graph { FilesGraph(model: model, row: nil, lanes: line.above?.next ?? [], width: width(graph, line.above)) }
            Text(day)
                .font(.system(size: rows.small, weight: .semibold))
                .foregroundStyle(model.foreground.opacity(0.6))
                .padding(.leading, line.graph == nil ? 10 : 4)
            Spacer(minLength: 0)
        }
        .frame(height: rows.height)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func uncommitted(_ count: Int) -> some View {
        if count > 0 {
            button(FolderState.uncommitted) {
                HStack(spacing: 0) {
                    Circle().strokeBorder(model.color(of: .modified), style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 1.5])).frame(width: 9, height: 9)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Uncommitted changes")
                        Text(count == 1 ? "1 file" : "\(count) files").font(.system(size: rows.small)).foregroundStyle(model.foreground.opacity(0.6))
                    }
                    Spacer(minLength: 0)
                }
            }
        } else if history.scope.file == nil {
            Text("No uncommitted changes").foregroundStyle(model.foreground.opacity(0.5)).padding(.leading, 22).frame(height: rows.height + 7)
        }
    }

    private func row(_ line: FilesHistory.Line) -> some View {
        let commit = line.commit
        return button(commit.id) {
            HStack(spacing: 0) {
                if let graph = line.graph { FilesGraph(model: model, row: graph, lanes: graph.past, width: width(graph, line.above)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: FileTree.shown(commit.title)).truncationMode(.tail)
                    HStack(spacing: 5) {
                        ForEach(commit.refs.prefix(2), id: \.self) { FilesRefChip(model: model, ref: $0) }
                        if commit.refs.count > 2 { Text("+\(commit.refs.count - 2)") }
                        Text(verbatim: "\(commit.date.formatted(date: .omitted, time: .shortened)) · \(commit.short) · \(FileTree.shown(commit.author))")
                    }
                    .font(.system(size: rows.small))
                    .foregroundStyle(model.foreground.opacity(0.6))
                }
                .lineLimit(1)
                .padding(.leading, line.graph == nil ? 10 : 4)
                Spacer(minLength: 6)
                if let file = commit.file { FilesLineCounts(model: model, added: file.added, removed: file.removed, size: rows.small) }
            }
        }
        .toolTip(([commit.title] + commit.refs.map(\.name)).map(FileTree.shown).joined(separator: "\n"), isShown: model.toolTipsShown)
        .contextMenu {
            if let github = history.found?.github {
                let page = github.page(of: commit.id)
                Button("Open on GitHub") { page.map { _ = HtmlOverlayRegistry.shared.browser.open($0) } }.disabled(page == nil)
                Divider()
            }
            Button("Copy Commit ID") { HtmlOverlayRegistry.shared.sharing.copy(commit.id) }
            Button("Copy Title") { HtmlOverlayRegistry.shared.sharing.copy(commit.title) }
        }
    }

    private func button(_ id: String, @ViewBuilder label: () -> some View) -> some View {
        let isPicked = history.picked == id
        return Button { model.page?.pick(commit: id) } label: {
            label()
                .padding(.trailing, 10)
                // two lines of text
                .frame(height: rows.height + rows.fontSize + 4)
                .background(isPicked ? (model.focused ? model.accent.opacity(0.35) : model.foreground.opacity(0.16))
                    : hovered == id ? model.foreground.opacity(0.07) : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .onHover { hovered = $0 ? id : hovered == id ? nil : hovered }
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .id(id)
    }

    private func width(_ row: FolderGraph.Row, _ above: FolderGraph.Row?) -> CGFloat {
        let last = ([row.lane] + row.above + row.next + (above?.next ?? [])).max() ?? 0
        return FilesGraph.x(last) + 8
    }
}

/// FilesGraph draws one row's lines, `lanes` being those that go straight through, and the commit's dot over them.
private struct FilesGraph: View {
    let model: FilesModel
    let row: FolderGraph.Row?
    let lanes: [Int]
    let width: CGFloat

    // more lanes than these are drawn over the last one
    static func x(_ lane: Int) -> CGFloat { 11 + CGFloat(min(lane, 7)) * 11 }

    var body: some View {
        Canvas { context, size in
            func line(_ from: CGPoint, _ to: CGPoint, _ lane: Int) {
                var path = Path()
                path.move(to: from)
                let middle = (from.y + to.y) / 2
                path.addCurve(to: to, control1: CGPoint(x: from.x, y: middle), control2: CGPoint(x: to.x, y: middle))
                context.stroke(path, with: .color(color(lane)), lineWidth: 1.5)
            }
            for lane in lanes { line(CGPoint(x: Self.x(lane), y: 0), CGPoint(x: Self.x(lane), y: size.height), lane) }
            guard let row else { return }
            let dot = CGPoint(x: Self.x(row.lane), y: size.height / 2)
            for lane in row.above { line(CGPoint(x: Self.x(lane), y: 0), dot, lane) }
            for lane in row.below { line(dot, CGPoint(x: Self.x(lane), y: size.height), lane) }
            let circle = Path(ellipseIn: CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8))
            context.fill(circle, with: .color(row.below.count > 1 ? model.background : color(row.lane)))
            context.stroke(circle, with: .color(color(row.lane)), lineWidth: 1.5)
        }
        .frame(width: width)
        .accessibilityHidden(true)
    }

    private func color(_ lane: Int) -> Color {
        let theme = model.theme, colors = [theme.linkColor, theme.addedColor, theme.color(of: .note), theme.removedColor]
        return Color(nsColor: colors[lane % colors.count])
    }
}

private struct FilesRefChip: View {
    let model: FilesModel
    let ref: FolderCommit.Ref
    private let rows = ListRows.shared

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: ref.kind == .tag ? "tag" : ref.kind == .remote ? "cloud" : "arrow.triangle.branch").font(.system(size: 8))
            Text(verbatim: FileTree.shown(ref.name)).foregroundStyle(model.foreground).font(.system(size: rows.small - 2, weight: ref.isHead ? .bold : .medium)).truncationMode(.middle)
        }
        .padding(.horizontal, 5)
        .frame(height: rows.small + 3)
        .frame(maxWidth: 130, alignment: .leading)
        .fixedSize()
        .background(model.foreground.opacity(ref.isHead ? 0.24 : 0.12), in: RoundedRectangle(cornerRadius: 4))
        .accessibilityLabel("\(ref.kind.rawValue) \(ref.name)")
    }
}

struct FilesLineCounts: View {
    let model: FilesModel
    let added: Int?
    let removed: Int?
    var size: CGFloat = 11

    var body: some View {
        HStack(spacing: 5) {
            if let added, added > 0 || removed == 0 { Text("+\(added)").foregroundStyle(model.color(of: .added)) }
            if let removed, removed > 0 { Text("−\(removed)").foregroundStyle(model.color(of: .deleted)) }
        }
        .font(.system(size: size))
        .monospacedDigit()
        .fixedSize()
    }
}

/// FilesCommit stands in the place of the file: the picked commit, its files, and a hole the page of the lines it changed
/// in one of them is laid over.
struct FilesCommit: View {
    let model: FilesModel
    @State private var hovered: String?
    @State private var messageHeight: CGFloat = 0
    /// isNarrow puts the files above the lines, which would have no room beside them.
    @State private var isNarrow = false
    private let rows = ListRows.shared
    private static let space = "files.commit"

    private var fileHeight: CGFloat { rows.height - 1 }

    private var history: FilesHistory { model.history }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let change = history.change {
                head(change)
                rule
                if history.stacks {
                    FilesStackBar(model: model, change: change, files: AnyView(fileRows(change).frame(height: min(420, listHeight(change)))))
                    rule
                }
                (isNarrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))) {
                    if history.scope.file == nil, !history.stacks {
                        files(change)
                        Rectangle().fill(model.rule).frame(width: isNarrow ? nil : 1, height: isNarrow ? 1 : nil)
                    }
                    VStack(spacing: 0) {
                        if !history.stacks, let file = history.shown { name(file); rule }
                        lines
                    }
                }
            } else {
                Text(history.changeProblem ?? model.message ?? "").foregroundStyle(model.foreground.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(model.foreground)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(model.background)
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: Bool.self) { $0.size.width < 640 } action: { isNarrow = $0 }
        .environment(\.showsPointer, model.takesPointer)
        .accessibilityIdentifier("files.commit")
    }

    private var rule: some View { Rectangle().fill(model.rule).frame(height: 1) }

    private var lines: some View {
        Text(model.message ?? "")
            .font(.system(size: 13))
            .foregroundStyle(model.foreground.opacity(0.6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { model.page?.filesView.hole = $0 }
    }

    private func head(_ change: FolderChange) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: change.commit.map { FileTree.shown($0.title) } ?? "Uncommitted changes")
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(3)
                .accessibilityAddTraits(.isHeader)
            let body = Self.text(change.body)
            if !body.isEmpty {
                // a long message scrolls, so the lines keep most of the page
                ScrollView { message(body).onGeometryChange(for: CGFloat.self, of: \.size.height) { messageHeight = $0 } }
                    .frame(height: min(messageHeight, 150))
                    .scrollBounceBehavior(.basedOnSize)
            }
            if let commit = change.commit { facts(commit) }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func message(_ body: String) -> some View {
        Text(verbatim: body).lineSpacing(3).foregroundStyle(model.foreground.opacity(0.88)).frame(maxWidth: 800, alignment: .leading)
    }

    private func facts(_ commit: FolderCommit) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { made(commit); ids(commit) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 14) { made(commit) }
                HStack(spacing: 14) { ids(commit) }
            }
        }
        .lineLimit(1)
        .foregroundStyle(model.foreground.opacity(0.6))
    }

    @ViewBuilder private func made(_ commit: FolderCommit) -> some View {
        Text(verbatim: FileTree.shown(commit.author))
        Text(commit.date.formatted(date: .abbreviated, time: .shortened)).layoutPriority(1)
    }

    private func ids(_ commit: FolderCommit) -> some View {
        Group {
            link(commit.short, "doc.on.doc", help: "Copy the commit id") { HtmlOverlayRegistry.shared.sharing.copy(commit.id) }
            ForEach(commit.parents, id: \.self) { parent in
                HStack(spacing: 4) {
                    Text(parent == commit.parents.first ? "parent" : "merged")
                    link(String(parent.prefix(8)), nil, help: "Show this commit") { model.page?.pick(commit: parent) }
                }
            }
            if let github = model.history.found?.github {
                let page = github.page(of: commit.id)
                Button { page.map { _ = HtmlOverlayRegistry.shared.browser.open($0) } } label: {
                    HStack(spacing: 4) {
                        Text("Open on GitHub")
                        Image(systemName: "arrow.up.forward").font(.system(size: 10))
                    }
                    .foregroundStyle(page == nil ? model.foreground.opacity(0.4) : Color(nsColor: model.theme.linkColor))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .disabled(page == nil)
                .pointer(page == nil ? .arrow : .pointingHand)
                .toolTip(page == nil ? "This commit is not pushed yet" : "Show this commit on GitHub", isShown: model.toolTipsShown)
            }
        }
    }

    private func link(_ text: String, _ symbol: String?, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(text).font(.system(size: 12, design: .monospaced))
                if let symbol { Image(systemName: symbol).font(.system(size: 10)) }
            }
            .foregroundStyle(symbol == nil ? Color(nsColor: model.theme.linkColor) : model.foreground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .toolTip(help, isShown: model.toolTipsShown)
    }

    private func files(_ change: FolderChange) -> some View {
        let files = change.files
        return VStack(spacing: 0) {
            HStack {
                Text(files.count == 1 ? "1 file" : "\(files.count) files").fontWeight(.semibold)
                Spacer(minLength: 6)
                FilesLineCounts(model: model, added: change.total(\.added), removed: change.total(\.removed))
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            rule
            fileRows(change)
        }
        .frame(width: isNarrow ? nil : 270, height: isNarrow ? min(180, 29 + listHeight(change)) : nil)
    }

    private func listHeight(_ change: FolderChange) -> CGFloat {
        8 + fileHeight * CGFloat(change.files.count + Set(change.files.map { FileTree.parent(of: $0.path) }.filter { !$0.isEmpty }).count)
    }

    private func fileRows(_ change: FolderChange) -> some View {
        let files = change.files
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(files.indices, id: \.self) { index in
                        let folder = FileTree.parent(of: files[index].path)
                        if !folder.isEmpty, index == 0 || FileTree.parent(of: files[index - 1].path) != folder {
                            Text(verbatim: FileTree.shown(folder)).font(.system(size: rows.small)).foregroundStyle(model.foreground.opacity(0.6))
                                .lineLimit(1).truncationMode(.head).padding(.horizontal, 10).frame(height: fileHeight)
                        }
                        row(files[index]).id(files[index].path)
                    }
                }
                .padding(.vertical, 4)
            }
            .onAppear { if let file = history.file { proxy.scrollTo(file) } }
            .onChange(of: history.file) { if let file = history.file { proxy.scrollTo(file) } }
        }
    }

    private func row(_ file: FolderChange.File) -> some View {
        let isShown = file.path == history.file
        return Button { model.page?.pick(file: file) } label: {
            HStack(spacing: 8) {
                Text(verbatim: FileTree.shown((file.path as NSString).lastPathComponent)).lineLimit(1).truncationMode(.middle).strikethrough(file.mark == .deleted)
                Spacer(minLength: 0)
                FilesLineCounts(model: model, added: file.added, removed: file.removed, size: rows.small)
                Text(file.mark.rawValue).font(.system(size: rows.small, weight: .bold, design: .monospaced)).foregroundStyle(model.color(of: file.mark))
            }
            .font(.system(size: rows.fontSize))
            .padding(.leading, 18).padding(.trailing, 10)
            .frame(height: fileHeight)
            .background(isShown ? model.foreground.opacity(0.16) : hovered == file.path ? model.foreground.opacity(0.07) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .contextMenu { FilesRowItems(model: model, path: file.path, isFolder: false, isDeleted: model.page?.isGone(file.path) == true) }
        .onHover { hovered = $0 ? file.path : hovered == file.path ? nil : hovered }
        .toolTip(FileTree.shown(file.from.map { "\($0) → \(file.path)" } ?? file.path), isShown: model.toolTipsShown)
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }

    private func name(_ file: FolderChange.File) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: FileTree.shown((file.path as NSString).lastPathComponent)).fontWeight(.semibold).layoutPriority(1)
            Text(verbatim: FileTree.shown(FileTree.parent(of: file.path))).foregroundStyle(model.foreground.opacity(0.6)).truncationMode(.head)
            Spacer(minLength: 6)
            FilesLineCounts(model: model, added: file.added, removed: file.removed)
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: 28)
    }

    // git wraps a message by hand: the lines of a paragraph or a list's item are joined, indented code kept, trailers left out
    private static func text(_ body: String) -> String {
        var lines = body.components(separatedBy: "\n").map(FileTree.shown)
        while let last = lines.last?.lowercased(), last.isEmpty || last.hasPrefix("co-authored-by:") || last.hasPrefix("signed-off-by:") { lines.removeLast() }
        return lines.reduce(into: "") { text, line in
            let starts = line.hasPrefix("    ") || line.first.map { $0.isNumber || "-*#>|\t".contains($0) } ?? true
            text += text.isEmpty ? line : starts || text.hasSuffix("\n") ? "\n" + line : " " + line.drop { $0 == " " }
        }
        .replacingOccurrences(of: "\n\n\n", with: "\n\n")
    }
}
