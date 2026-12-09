import ClaudeUsage
import SwiftUI

/// What each tool and each MCP server cost in a period.
struct UsageToolsView: View {
    let model: ClaudeUsageModel
    @Bindable var navigation: UsageNavigation
    let configuration: String?
    @State private var rows: [ToolRow]?
    /// The titles of the lists shown in full.
    @State private var opened: Set<String> = []

    private static let shownRows = 8

    private struct Request: Hashable {
        var period: UsagePeriod
        var configuration: String?
        var count: Int
        var newest: Date?
    }

    var body: some View {
        let start = navigation.period.start()
        let sessions = model.sessions(of: configuration).filter { $0.updatedAt >= start }
        Group {
            if let rows {
                if let row = rows.first(where: { $0.id == navigation.tool }) {
                    one(row)
                } else if rows.isEmpty {
                    UsageNotice(text: "No tool was used in this period.")
                } else {
                    all(rows)
                }
            } else {
                UsageNotice(text: "Reading \(sessions.count) sessions…", isWorking: true)
            }
        }
        .task(id: Request(period: navigation.period, configuration: configuration, count: sessions.count, newest: sessions.first?.updatedAt)) {
            let found = await Background.run(.userInitiated) { ToolRow.rows(ToolUse.read(sessions)) }
            if !Task.isCancelled { rows = found }
        }
    }

    private func all(_ rows: [ToolRow]) -> some View {
        UsageColumn { room in
            VStack(alignment: .leading, spacing: 4) {
                Text("\(rows[0].name) cost \(UsageFormat.dollars(rows[0].costMicros))").font(.system(size: 26, weight: .semibold))
                Text("The most of all tools. Click a tool to see where it was used.").usageSecondary()
            }
            let servers = rows.filter(\.isServer)
            let shown = room.rows(Self.shownRows, height: room.isWide ? 34 : 68)
            UsageSplit(room: room) {
                list("Built-in tools", rows.filter { !$0.isServer }, most: rows[0].costMicros, shown: shown)
            } second: {
                list("MCP servers", servers, most: rows[0].costMicros, shown: shown)
            }
        }
    }

    @ViewBuilder private func list(_ title: String, _ rows: [ToolRow], most: Int, shown: Int) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                UsageHeading(title).padding(.bottom, 6)
                ForEach(rows.prefix(opened.contains(title) ? rows.count : shown)) { row in
                    Button { navigation.tool = row.id } label: {
                        UsageCostRow(name: row.name, part: share(row.costMicros, most), cost: row.costMicros)
                    }
                    .buttonStyle(UsageRowStyle())
                    .help(numbers(row))
                }
                if rows.count > shown {
                    UsageDisclosure(title: opened.contains(title) ? "Show fewer" : "Show \(rows.count - shown) more",
                                    isOpen: Binding { opened.contains(title) } set: { if $0 { opened.insert(title) } else { opened.remove(title) } })
                        .padding(.top, 8)
                }
            }
        }
    }

    private func one(_ row: ToolRow) -> some View {
        UsageColumn { room in
            VStack(alignment: .leading, spacing: 10) {
                Button { navigation.tool = nil } label: {
                    Label("All tools", systemImage: "chevron.left").usageSecondary().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.name).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                    Text("\(UsageFormat.dollars(row.costMicros)), \(numbers(row))").usageSecondary()
                }
            }
            UsageSplit(room: room) {
                projects(row)
            } second: {
                calls(row)
            }
        }
    }

    private func projects(_ row: ToolRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            UsageHeading("By project").padding(.bottom, 6)
            ForEach(row.projects, id: \.name) { project in
                UsageCostRow(name: project.name, part: share(project.costMicros, row.projects[0].costMicros), cost: project.costMicros)
            }
        }
    }

    @ViewBuilder private func calls(_ row: ToolRow) -> some View {
            if !row.top.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    UsageHeading("Costliest calls").padding(.bottom, 6)
                    ForEach(Array(row.top.enumerated()), id: \.offset) { _, call in
                        Button {
                            if let session = model.session(call.session) { navigation.open(session) }
                        } label: {
                            HStack(spacing: 16) {
                                Text(call.call.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text(UsageFormat.dollars(call.call.costMicros)).fontWeight(.medium).monospacedDigit()
                            }
                            .frame(height: 34)
                        }
                        .buttonStyle(UsageRowStyle())
                        .help("Open the session: \(model.session(call.session)?.title ?? call.session)")
                    }
                }
            }
    }

    private func share(_ cost: Int, _ most: Int) -> Double { most > 0 ? Double(cost) / Double(most) : 0 }

    private func numbers(_ row: ToolRow) -> String {
        "\(row.calls) \(row.calls == 1 ? "call" : "calls") in \(row.sessions) \(row.sessions == 1 ? "session" : "sessions")"
            + (row.errors > 0 ? ", \(row.errors) failed" : "")
    }
}
