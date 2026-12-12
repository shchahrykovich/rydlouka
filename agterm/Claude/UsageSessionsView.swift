import ClaudeUsage
import SwiftUI

/// The sessions of a period, as a table that a click on a column sorts.
struct UsageSessionsView: View {
    let model: ClaudeUsageModel
    @Bindable var navigation: UsageNavigation
    /// nil stands for all configurations.
    let configuration: String?

    /// Codex gives no prices: its sessions show tokens, and they have no page of their own to open.
    private var isCodex: Bool { configuration == CodexUsage.configurationID }

    /// The width of the rows: a scroll bar that is always shown takes some of the window's.
    @State private var rowsWidth: CGFloat = .infinity

    var body: some View {
        GeometryReader { space in table(UsageColumns(width: space.size.width, hasConfiguration: configuration == nil)) }
    }

    private func table(_ columns: UsageColumns) -> some View {
        let start = navigation.period.start()
        let inPeriod = model.sessions(of: configuration).filter { $0.updatedAt >= start }
        let found = inPeriod.filter { UsageSearch.matches($0, navigation.query) }
        // a column that is not shown cannot say that it sorts
        let sort = columns.shown.contains(navigation.sort.column) ? navigation.sort : UsageSort()
        return VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 16) {
                summary(found)
                if !found.isEmpty { header(columns, sort) }
            }
            .padding(.top, 24)
            .usageWidth(margin: UsageRoom.margin - 12)
            .frame(maxWidth: rowsWidth)
            if found.isEmpty {
                UsageNotice(text: inPeriod.isEmpty ? "No \(isCodex ? "Codex" : "Claude") sessions in this period." : "No session matches the search.")
            } else {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(sort.apply(to: found, byTokens: isCodex, configurationName: configurationName)) { row($0, columns) }
                    }
                    .padding(.vertical, 6)
                    .usageWidth(margin: UsageRoom.margin - 12)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowsWidth = $0 }
                }
                // a new order is read from its top
                .id(sort)
            }
        }
    }

    private func header(_ columns: UsageColumns, _ sort: UsageSort) -> some View {
        line(columns, dot: Color.clear) { title($0, sort) }
            .font(.system(size: 12, weight: .medium))
            .frame(height: 28)
            .padding(.horizontal, 12)
    }

    private func title(_ column: UsageSort.Column, _ sort: UsageSort) -> some View {
        let isSorted = sort.column == column
        let arrow = Image(systemName: sort.isAscending ? "chevron.up" : "chevron.down")
            .font(.system(size: 8, weight: .semibold))
            .opacity(isSorted ? 1 : 0)
        return Button {
            navigation.sort = sort
            navigation.sort.choose(column)
        } label: {
            HStack(spacing: 4) {
                if column == .cost { arrow }
                Text(column == .cost && isCodex ? "Tokens" : column.rawValue).lineLimit(1)
                if column != .cost { arrow }
            }
            .opacity(isSorted ? 1 : 0.66)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: column == .cost ? .trailing : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \((column == .cost && isCodex ? "Tokens" : column.rawValue).lowercased())")
        .accessibilityValue(isSorted ? (sort.isAscending ? "Sorted, ascending" : "Sorted, descending") : "")
        .accessibilityIdentifier("usage-sort-\(column)")
    }

    /// The columns of the header and of every row.
    private func line(_ columns: UsageColumns, dot: some View, @ViewBuilder _ cell: @escaping (UsageSort.Column) -> some View) -> some View {
        HStack(spacing: columns.spacing) {
            dot.frame(width: 8, height: 8)
            ForEach(columns.shown, id: \.self) { column in
                let width = columns.width(of: column)
                cell(column).frame(minWidth: width ?? 0, maxWidth: width ?? .infinity, alignment: column == .cost ? .trailing : .leading)
            }
        }
    }

    private func summary(_ sessions: [UsageSession]) -> some View {
        let tokens = UsageFormat.tokens(sessions.reduce(0) { $0 + $1.usage.total })
        return HStack(spacing: 12) {
            Text(isCodex ? tokens + " tokens" : UsageFormat.dollars(sessions.reduce(0) { $0 + $1.costMicros }))
                .font(.system(size: 26, weight: .semibold))
                .fixedSize()
                .monospacedDigit()
                .help(isCodex ? "Codex writes the tokens of its sessions, not their prices." : "What the same model calls cost at API prices. \(tokens) tokens.")
                .accessibilityIdentifier("usage-total")
            Text(sessions.count == 1 ? "1 session" : "\(sessions.count) sessions").lineLimit(1).usageSecondary().padding(.top, 6)
            Spacer(minLength: 8)
            PageSearchField(prompt: "Session or folder", query: $navigation.query, label: "Search by session or folder", identifier: "usage-search")
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder private func row(_ session: UsageSession, _ columns: UsageColumns) -> some View {
        if isCodex {
            cells(session, columns)
                .padding(.horizontal, 12)
                .help("\(UsageFormat.tokens(session.usage.total)) tokens")
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("usage-session-\(session.id)")
        } else {
            claudeRow(session, columns)
        }
    }

    private func cells(_ session: UsageSession, _ columns: UsageColumns, state: RunningSession.State? = nil) -> some View {
        let dot = Circle()
            .fill(state == .waiting ? AnyShapeStyle(UsageColor.nearlyUsed) : AnyShapeStyle(.foreground.opacity(state == .working ? 0.9 : 0.35)))
            .opacity(state == nil ? 0 : 1)
        return line(columns, dot: dot) { column in
            switch column {
            case .session: Text(UsageSort.title(session)).lineLimit(1)
            case .folder: Text(session.project).lineLimit(1).truncationMode(.middle).usageSecondary()
            case .configuration: Text(configurationName(session)).lineLimit(1).usageSecondary()
            case .lastUsed: Text(UsageTime.moment(session.updatedAt, isShort: columns.isNarrow)).lineLimit(1).monospacedDigit().usageSecondary()
            case .cost: Text(isCodex ? UsageFormat.tokens(session.usage.total) : UsageFormat.dollars(session.costMicros)).fontWeight(.medium).monospacedDigit()
            }
        }
        .frame(height: 38)
    }

    private func claudeRow(_ session: UsageSession, _ columns: UsageColumns) -> some View {
        let state = model.running[session.id]?.state
        return Button { navigation.open(session) } label: { cells(session, columns, state: state) }
        .buttonStyle(UsageRowStyle())
        .padding(.horizontal, 12)
        .help([state.map(Self.name), "\(UsageFormat.tokens(session.usage.total)) tokens", columns.isNarrow && configuration == nil ? configurationName(session) : nil]
            .compactMap(\.self).joined(separator: " · "))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("usage-session-\(session.id)")
    }

    private func configurationName(_ session: UsageSession) -> String { model.configurations[session.configuration]?.name ?? "" }

    private static func name(_ state: RunningSession.State) -> String {
        switch state {
        case .waiting: "Waits for you"
        case .working: "Working"
        case .idle: "Open"
        }
    }
}

enum UsageSearch {
    static func matches(_ session: UsageSession, _ query: String) -> Bool {
        PageSearchField.matches(query, in: [session.title, session.directory, session.branch ?? "", session.id])
    }
}

/// The columns that fit in a page `width` points wide. The title and every row take the same widths from here.
struct UsageColumns: Equatable {
    let shown: [UsageSort.Column]
    let isNarrow: Bool
    private let folder: CGFloat

    init(width: CGFloat, hasConfiguration: Bool) {
        isNarrow = width < 700
        shown = hasConfiguration && !isNarrow ? [.session, .folder, .configuration, .lastUsed, .cost] : [.session, .folder, .lastUsed, .cost]
        folder = min(200, max(72, width * 0.2))
    }

    var spacing: CGFloat { isNarrow ? 8 : 12 }

    /// nil takes the room that is left.
    func width(of column: UsageSort.Column) -> CGFloat? {
        switch column {
        case .session: nil
        case .folder: folder
        case .configuration: 110
        case .lastUsed: isNarrow ? 78 : 120
        case .cost: 76
        }
    }
}

/// The order of the sessions: a click on a column's title sorts by it, and a second click turns the order around.
struct UsageSort: Hashable {
    enum Column: String {
        case session = "Session", folder = "Folder", configuration = "Configuration", lastUsed = "Last used", cost = "Cost"
    }

    private(set) var column = Column.lastUsed
    private(set) var isAscending = false

    /// Names begin with A, times with the newest and costs with the largest.
    mutating func choose(_ column: Column) {
        isAscending = self.column == column ? !isAscending : column != .lastUsed && column != .cost
        self.column = column
    }

    static func title(_ session: UsageSession) -> String { session.title.isEmpty ? "No title" : session.title }

    /// Equal sessions keep the newest first in both directions.
    /// `byTokens` sorts the cost column by tokens, for sessions without a cost.
    func apply(to sessions: [UsageSession], byTokens: Bool = false, configurationName: (UsageSession) -> String) -> [UsageSession] {
        func size(_ session: UsageSession) -> Int { byTokens ? session.usage.total : session.costMicros }
        return sessions.sorted { left, right in
            let order = switch column {
            case .session: Self.title(left).localizedStandardCompare(Self.title(right))
            case .folder: left.project.localizedStandardCompare(right.project)
            case .configuration: configurationName(left).localizedStandardCompare(configurationName(right))
            case .lastUsed: left.updatedAt.compare(right.updatedAt)
            case .cost: size(left) < size(right) ? ComparisonResult.orderedAscending : size(left) > size(right) ? .orderedDescending : .orderedSame
            }
            return order == .orderedSame ? left.updatedAt > right.updatedAt : order == (isAscending ? .orderedAscending : .orderedDescending)
        }
    }
}
