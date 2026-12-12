import ClaudeUsage
import SwiftUI

/// The parts every page of Usage is made of. Text takes the window's chrome color from the page, and the fainter
/// shades are opacities of it, so a light and a dark theme both work.
enum UsageColor {
    static let bar = Color(red: 0.36, green: 0.61, blue: 0.94)
    static let good = Color(red: 0.33, green: 0.75, blue: 0.37)
    static let nearlyUsed = Color.orange

    static func limit(_ isNearlyUsed: Bool) -> Color { isNearlyUsed ? nearlyUsed : good }

    /// The status bar battery's colors, the same as ccop's.
    static func today(_ part: Double) -> Color {
        Color(hue: LimitBattery.todayHue(part), saturation: 0.85, brightness: 0.78)
    }

    static func week(_ tone: LimitTone) -> Color {
        switch tone {
        case .ok: dynamic(0x1E8E4E, 0x3CCB7F)
        case .warn: dynamic(0xB26B00, 0xF2B13B)
        case .bad: dynamic(0xD23B2E, 0xFF6B5E)
        }
    }

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        })
    }

    static func group(_ group: SessionDetail.ContextGroup) -> Color {
        switch group {
        case .start: Color(white: 0.53)
        case .conversation: Color(red: 0.66, green: 0.55, blue: 0.91)
        case .files: Color(red: 0.88, green: 0.71, blue: 0.36)
        case .tools: Color(red: 0.31, green: 0.72, blue: 0.67)
        }
    }
}

extension SessionDetail.ContextGroup {
    var title: String {
        switch self {
        case .start: "Session start"
        case .conversation: "You and Claude"
        case .files: "Files"
        case .tools: "Commands and tools"
        }
    }
}

/// A part of a whole, as a bar.
struct UsageBar: View {
    let part: Double
    var color = UsageColor.bar
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().opacity(0.1)
                Capsule().fill(color).frame(width: max(part > 0 ? 2 : 0, space.size.width * min(1, part)))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A full-width row that answers to a click and shows it under the pointer.
struct UsageRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 7).opacity(configuration.isPressed ? 0.12 : isHovered ? 0.06 : 0))
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .padding(.horizontal, -10)
        }
    }
}

/// A name, a bar and a cost.
struct UsageCostRow: View {
    let name: String
    let part: Double
    let cost: Int

    var body: some View {
        HStack(spacing: 16) {
            Text(name).lineLimit(1).truncationMode(.middle).frame(width: 190, alignment: .leading)
            UsageBar(part: part)
            Text(UsageFormat.dollars(cost)).fontWeight(.medium).monospacedDigit().frame(minWidth: 64, alignment: .trailing)
        }
        .frame(height: 34)
        .accessibilityElement(children: .combine)
    }
}

struct UsageHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
    }
}

/// The scrolling page of everything but the lists. It tells its content how large the window is.
struct UsageColumn<Content: View>: View {
    var spacing: CGFloat = 28
    @ViewBuilder let content: (_ room: UsageRoom) -> Content

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) { content(UsageRoom(space.size)) }
                    .padding(.vertical, 28)
                    .usageWidth()
            }
        }
    }
}

struct UsageRoom: Equatable {
    /// The same as the tabs in the header.
    static let margin: CGFloat = 32
    /// In a wider line the eye loses the way from a name to its cost.
    static let widest: CGFloat = 1400

    /// Whether two columns fit side by side.
    let isWide: Bool
    /// Points over the height of a small window.
    private let extra: CGFloat

    init(_ size: CGSize) {
        isWide = size.width >= 1000
        extra = max(0, size.height - 640)
    }

    /// How many rows a list that shows `count` in a small window shows here.
    func rows(_ count: Int, height: CGFloat = 34) -> Int { count + Int(extra / height) }

    /// The height of a chart that is `height` in a small window.
    func chart(_ height: CGFloat) -> CGFloat { min(height + extra, height * 1.6) }
}

/// Two parts of a page: side by side in a wide window, else one under the other.
struct UsageSplit<First: View, Second: View>: View {
    let room: UsageRoom
    var spacing: CGFloat = 28
    @ViewBuilder let first: First
    @ViewBuilder let second: Second

    var body: some View {
        let layout = room.isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: 64)) : AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
        layout {
            VStack(alignment: .leading, spacing: spacing) { first }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: spacing) { second }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Tabs with a line under the chosen one.
struct UsageTabs<Tab: Hashable & RawRepresentable & CaseIterable>: View where Tab.RawValue == String, Tab.AllCases: RandomAccessCollection {
    @Binding var selection: Tab
    var spacing: CGFloat = 24
    var height: CGFloat = 52
    /// The page, for the identifiers of its tabs.
    var page = "usage"
    /// A number beside the name.
    var count: (Tab) -> Int? = { _ in nil }
    /// Tabs that hold something waiting for the user, marked as the sidebar marks their page.
    var needsAction: (Tab) -> Bool = { _ in false }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Tab.allCases, id: \.self) { tab in
                Button { selection = tab } label: {
                    HStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Text(tab.rawValue).fontWeight(.medium)
                            if let count = count(tab) { Text("\(count)").font(.system(size: 11)).monospacedDigit().opacity(0.7) }
                        }
                        .opacity(selection == tab ? 1 : 0.66)
                        if needsAction(tab) { ActionNeededMark().accessibilityLabel("Action needed") }
                    }
                        .fixedSize()
                        .frame(height: height)
                        .overlay(alignment: .bottom) { Rectangle().frame(height: 2).opacity(selection == tab ? 1 : 0) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
                .accessibilityIdentifier("\(page)-tab-\(tab.rawValue.lowercased())")
            }
        }
    }
}

/// A choice shown as its text and a small arrow.
struct UsagePicker<Value: Hashable>: View {
    let name: String
    let choices: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        Menu {
            Picker(name, selection: $selection) {
                ForEach(choices, id: \.value) { Text($0.title).tag($0.value) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(choices.first { $0.value == selection }?.title ?? "").font(.system(size: 13)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .opacity(0.8)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(name)
        .accessibilityValue(choices.first { $0.value == selection }?.title ?? "")
    }
}

/// Text with an arrow that shows or hides what is under it.
struct UsageDisclosure: View {
    let title: String
    @Binding var isOpen: Bool

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .font(.system(size: 13))
            .opacity(0.66)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? "Open" : "Closed")
    }
}

/// What a page shows instead of its content.
struct UsageNotice: View {
    let text: String
    var isWorking = false

    var body: some View {
        VStack(spacing: 10) {
            if isWorking { ProgressView().controlSize(.small) }
            Text(text).multilineTextAlignment(.center).opacity(0.66)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// As wide as the window, up to `UsageRoom.widest`.
    func usageWidth(margin: CGFloat = UsageRoom.margin) -> some View {
        frame(maxWidth: UsageRoom.widest, alignment: .leading)
            .padding(.horizontal, margin)
            .frame(maxWidth: .infinity)
    }

    /// The second, fainter line of a text.
    func usageSecondary() -> some View { font(.system(size: 13)).opacity(0.66) }
}

/// Dates and durations as Usage writes them.
enum UsageTime {
    static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "Yesterday"
        case 2 ..< 7: return date.formatted(.dateTime.weekday(.wide))
        default:
            let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
            return date.formatted(sameYear ? .dateTime.day().month(.wide) : .dateTime.day().month(.wide).year())
        }
    }

    /// `18:00` today, else with its day: `Yesterday, 18:00` or `3 Dec, 18:00`. A short one leaves out that time.
    static func moment(_ date: Date, isShort: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return clock(date) }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            let day = day(date, now: now, calendar: calendar)
            return (day == "Yesterday" ? day : date.formatted(.dateTime.day().month(.abbreviated))) + (isShort ? "" : ", " + clock(date))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func length(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if seconds < 60 { return "\(max(0, Int(seconds.rounded()))) s" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// `Thu, 18:00`.
    static func reset(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated)) + ", " + clock(date) }
}
