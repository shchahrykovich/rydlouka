import agtermCore
import SwiftUI

/// A day or a week of runs, past and planned, with the chosen one beside it.
struct AutomationsCalendar: View {
    let snapshot: AutomationSnapshot
    @Bindable var place: AutomationsPlace
    let deeds: AutomationDeeds
    let now: Date

    static let hoursWidth: CGFloat = 44
    private static let smallestHour: CGFloat = 21

    private var days: [Date] {
        place.span == .day ? [Calendar.current.startOfDay(for: place.date)] : AutomationCalendar.week(of: place.date)
    }

    var body: some View {
        let days = days
        let end = days.last.flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) } ?? now
        let marks = AutomationCalendar.marks(nodes: snapshot.jobs, runs: snapshot.runs, during: days[0] ..< end, now: now, paused: snapshot.status.paused) {
            place.only == nil || place.only == $0
        }
        let calendar = AutomationCalendar(marks)
        let chosen = marks.first { $0.id == place.mark } ?? standard(marks)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar(days)
                PageLine()
                heads(days, marks)
                PageLine()
                ForEach(calendar.lines, id: \.job) { line in
                    AutomationStrip(job: line.job, words: snapshot.jobs.first { $0.id == line.job }?.words ?? "", days: days, marks: line.marks,
                                    chosen: chosen?.id) { place.mark = $0.id }
                    PageLine()
                }
                grid(days, calendar.grid, chosen: chosen?.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().opacity(0.1).frame(width: 1)
            AutomationMarkPanel(mark: chosen, marks: marks, snapshot: snapshot, period: place.span == .day ? "This day" : "This week", deeds: deeds, now: now)
                .frame(width: 260)
        }
    }

    /// What the panel shows until the user chooses: what runs now, else the last run, else the next one.
    private func standard(_ all: [AutomationMark]) -> AutomationMark? {
        // a monitor always runs, so it would hide everything else
        let monitors = Set(snapshot.jobs.filter { $0.monitor != nil }.map(\.id))
        let others = all.filter { !monitors.contains($0.job) }
        return Self.main(others.isEmpty ? all : others)
    }

    /// The run in progress, else the last one that ran, else the first one planned.
    static func main(_ marks: [AutomationMark]) -> AutomationMark? {
        marks.first { $0.state == .running } ?? marks.filter { $0.state != .planned }.max { $0.start < $1.start } ?? marks.min { $0.start < $1.start }
    }

    // MARK: - The bar

    private func toolbar(_ days: [Date]) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                step("chevron.left", -1)
                Button("Today") { place.date = now }.buttonStyle(AutomationButtonStyle()).accessibilityIdentifier("automations-today")
                step("chevron.right", 1)
            }
            Text(title(days)).font(.system(size: 15, weight: .semibold)).lineLimit(1).accessibilityIdentifier("automations-period")
            Spacer(minLength: 4)
            UsagePicker(name: "Jobs", choices: [(nil, "All jobs")] + snapshot.jobs.map { (Optional($0.id), $0.id) }, selection: $place.only)
                .fixedSize()
            Picker("Show", selection: $place.span) { ForEach(AutomationsPlace.Span.allCases, id: \.self) { Text($0.rawValue) } }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("automations-span")
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }

    private func step(_ symbol: String, _ by: Int) -> some View {
        Button { place.date = Calendar.current.date(byAdding: place.span == .day ? .day : .weekOfYear, value: by, to: place.date) ?? place.date } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
        }
        .buttonStyle(AutomationButtonStyle())
        .accessibilityLabel("\(by < 0 ? "Previous" : "Next") \(place.span.rawValue.lowercased())")
    }

    private func title(_ days: [Date]) -> String {
        guard let first = days.first, let last = days.last, days.count > 1 else {
            return place.date.formatted(Date.FormatStyle(locale: Self.english).weekday(.wide).day().month(.wide).year())
        }
        let (start, end) = (Calendar.current.dateComponents([.month, .year], from: first), Calendar.current.dateComponents([.month, .year], from: last))
        let style = Date.FormatStyle(locale: Self.english)
        let from = start == end ? first.formatted(style.day()) : start.year == end.year ? first.formatted(style.day().month(.wide))
            : first.formatted(style.day().month(.wide).year())
        return "\(from) to \(last.formatted(style.day().month(.wide).year()))"
    }

    /// The app speaks English, with the day before the month.
    static let english = Locale(identifier: "en_GB")

    private func heads(_ days: [Date], _ marks: [AutomationMark]) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.hoursWidth)
            ForEach(days, id: \.self) { day in
                let mine = marks.filter { Calendar.current.isDate($0.start, inSameDayAs: day) }
                Button {
                    place.date = day
                    place.span = place.span == .day ? .week : .day
                } label: { head(day, mine) }
                    .buttonStyle(.plain)
                    .toolTip(place.span == .day ? "Show the week" : "Show this day alone")
                    .accessibilityIdentifier("automations-day-\(Calendar.current.component(.day, from: day))")
            }
        }
        .frame(height: 40)
        .padding(.trailing, 10)
    }

    private func head(_ day: Date, _ marks: [AutomationMark]) -> some View {
        let isToday = Calendar.current.isDate(day, inSameDayAs: now)
        let (ran, failed) = (marks.count { $0.state != .planned }, marks.count { $0.state == .failed })
        let planned = marks.count - ran
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(day.formatted(Date.FormatStyle(locale: Self.english).weekday(.abbreviated))).opacity(0.65)
                Text("\(Calendar.current.component(.day, from: day))")
                    .foregroundStyle(isToday ? AnyShapeStyle(.white) : AnyShapeStyle(.foreground))
                    .padding(.horizontal, 5)
                    .background { if isToday { Capsule().fill(AutomationColor.button) } }
            }
            .font(.system(size: 12, weight: .semibold))
            HStack(spacing: 0) {
                Text(ran > 0 ? "\(ran) ran" : planned > 0 ? "\(planned) planned" : "").opacity(0.6)
                if failed > 0 { Text(" · \(failed) failed").foregroundStyle(AutomationColor.failed) }
            }
            .font(.system(size: 10.5))
        }
        .lineLimit(1)
        .padding(.leading, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: - The hours

    private func grid(_ days: [Date], _ marks: [AutomationMark], chosen: String?) -> some View {
        GeometryReader { space in
            let hour = max(Self.smallestHour, (space.size.height - 16) / 24)
            ScrollView {
                HStack(spacing: 0) {
                    ZStack(alignment: .topTrailing) {
                        Color.clear
                        ForEach(Array(stride(from: 2, to: 24, by: 2)), id: \.self) { number in
                            Text("\(number < 10 ? "0" : "")\(number):00").font(.system(size: 10)).monospacedDigit().opacity(0.5)
                                .offset(x: -6, y: CGFloat(number) * hour - 6)
                        }
                    }
                    .frame(width: Self.hoursWidth)
                    .accessibilityHidden(true)
                    ForEach(days, id: \.self) { day in
                        AutomationDayColumn(day: day, marks: marks.filter { Calendar.current.isDate($0.start, inSameDayAs: day) }, hour: hour,
                                            isAlone: days.count == 1, chosen: chosen, now: now) { place.mark = $0.id }
                    }
                }
                .frame(height: hour * 24)
                .background {
                    Canvas { context, size in
                        for line in 0 ... 24 {
                            let y = CGFloat(line) * hour
                            context.fill(Path(CGRect(x: Self.hoursWidth, y: y, width: size.width - Self.hoursWidth, height: 1)), with: .style(.foreground.opacity(0.07)))
                        }
                    }
                }
                .padding(.trailing, 10)
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automations-grid")
    }
}

private struct AutomationDayColumn: View {
    let day: Date
    let marks: [AutomationMark]
    /// The height of an hour.
    let hour: CGFloat
    let isAlone: Bool
    let chosen: String?
    let now: Date
    let choose: (AutomationMark) -> Void

    var body: some View {
        let isToday = Calendar.current.isDate(day, inSameDayAs: now)
        GeometryReader { space in
            ZStack(alignment: .topLeading) {
                Rectangle().fill(isToday && !isAlone ? AnyShapeStyle(AutomationColor.button.opacity(0.06)) : AnyShapeStyle(.clear))
                Rectangle().opacity(0.07).frame(width: 1)
                ForEach(AutomationBlock.blocks(marks, day: day, now: now)) { block in
                    let width = (space.size.width - 5) / CGFloat(block.lanes)
                    button(block)
                        .frame(width: max(4, width - 1), height: CGFloat(block.bottom - block.top) / 60 * hour)
                        .offset(x: 3 + CGFloat(block.lane) * width, y: CGFloat(block.top) / 60 * hour)
                }
                if isToday {
                    ZStack(alignment: .leading) {
                        Rectangle().frame(height: 2)
                        Circle().frame(width: 8, height: 8).offset(x: -4)
                    }
                    .foregroundStyle(Color(red: 1, green: 0.37, blue: 0.34))
                    .offset(y: CGFloat(now.timeIntervalSince(day) / 3600) * hour - 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private func button(_ block: AutomationBlock) -> some View {
        let mark = block.mark
        let color = AutomationColor.state(mark.state)
        let shape = RoundedRectangle(cornerRadius: 3)
        let time = AutomationText.clock(mark.start)
        return Button { choose(mark) } label: {
            Text("\(time) \(mark.job)").font(.system(size: 10)).lineLimit(1)
                .opacity(mark.state == .planned ? 0.75 : 1)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background { if let color { shape.fill(color.opacity(0.24)) } }
                .overlay {
                    if let color { shape.strokeBorder(color.opacity(0.7)) } else { shape.strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2])).opacity(0.4) }
                }
                .overlay { if mark.id == chosen { shape.strokeBorder(lineWidth: 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .toolTip("\(mark.job), \(time), \(mark.state.name)")
        .accessibilityLabel("\(mark.job), \(time), \(mark.state.name)")
        .accessibilityAddTraits(mark.id == chosen ? .isSelected : [])
        .accessibilityIdentifier("automations-mark-\(mark.id)")
    }
}

/// A job that runs so often that its blocks would fill the grid: one line, a tick for each run.
private struct AutomationStrip: View {
    let job: String
    let words: String
    let days: [Date]
    let marks: [AutomationMark]
    let chosen: String?
    let choose: (AutomationMark) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(job).fontWeight(.semibold)
                Text(words).opacity(0.65)
            }
            .font(.system(size: 11))
            .lineLimit(1)
            .padding(.leading, AutomationsCalendar.hoursWidth + 6)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { AutomationsCalendar.main(marks).map(choose) }
            HStack(spacing: 0) {
                Color.clear.frame(width: AutomationsCalendar.hoursWidth)
                ForEach(days, id: \.self) { day in
                    line(day, marks.filter { Calendar.current.isDate($0.start, inSameDayAs: day) })
                        .padding(.leading, 6)
                        .padding(.trailing, 4)
                }
            }
            .frame(height: 14)
        }
        .padding(.vertical, 6)
        .padding(.trailing, 10)
        .background { Rectangle().opacity(0.03) }
        .contentShape(Rectangle())
        .onTapGesture { AutomationsCalendar.main(marks).map(choose) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automations-strip-\(job)")
    }

    private func line(_ day: Date, _ marks: [AutomationMark]) -> some View {
        let (ran, failed) = (marks.count { $0.state != .planned }, marks.count { $0.state == .failed })
        let tip = ran > 0 ? AutomationText.count(of: ran, failed: failed) : "\(marks.count) planned"
        return GeometryReader { space in
            let width = space.size.width
            let place = { (mark: AutomationMark) in CGFloat(mark.start.timeIntervalSince(day) / 86400) * width }
            Canvas { context, size in
                let bar = CGRect(x: 0, y: 3, width: size.width, height: 8)
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .style(.foreground.opacity(0.07)))
                var planned = -CGFloat.infinity
                for mark in marks where mark.state != .failed {
                    let x = place(mark)
                    if mark.state == .planned {
                        // in a narrow day the ticks would run together
                        guard x - planned >= 3 else { continue }
                        planned = x
                        context.fill(Path(CGRect(x: x, y: 3, width: 1, height: 8)), with: .style(.foreground.opacity(0.28)))
                    } else {
                        context.fill(Path(CGRect(x: x, y: 3, width: 1.4, height: 8)), with: .color(AutomationColor.state(mark.state)?.opacity(0.8) ?? .clear))
                    }
                }
                for mark in marks where mark.state == .failed {
                    context.fill(Path(roundedRect: CGRect(x: place(mark) - 1, y: 0, width: 3, height: 14), cornerRadius: 1), with: .color(AutomationColor.failed))
                }
                if let mark = marks.first(where: { $0.id == chosen }) {
                    context.stroke(Path(roundedRect: CGRect(x: place(mark) - 2, y: 1, width: 5, height: 12), cornerRadius: 2.5), with: .style(.foreground), lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in (Self.nearest(to: point.x, in: marks, place) ?? AutomationsCalendar.main(self.marks)).map(choose) }
        }
        .toolTip(tip)
        .accessibilityElement()
        .accessibilityLabel("\(AutomationText.day(day)): \(tip)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { (marks.last { $0.state != .planned } ?? marks.first).map(choose) }
    }

    /// A failed run is wide, so it wins over its neighbors.
    private static func nearest(to x: CGFloat, in marks: [AutomationMark], _ place: (AutomationMark) -> CGFloat) -> AutomationMark? {
        func closest(_ marks: [AutomationMark]) -> AutomationMark? { marks.min { abs(place($0) - x) < abs(place($1) - x) } }
        if let failed = closest(marks.filter { $0.state == .failed }), abs(place(failed) - x) <= 4 { return failed }
        return closest(marks)
    }
}

/// The chosen run and what can be done with it, over the counts of the shown days.
private struct AutomationMarkPanel: View {
    let mark: AutomationMark?
    let marks: [AutomationMark]
    let snapshot: AutomationSnapshot
    let period: String
    let deeds: AutomationDeeds
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let mark {
                details(mark, run: mark.run.flatMap { id in snapshot.runs.first { $0.id == id } }, node: snapshot.jobs.first { $0.id == mark.job })
            } else {
                Text("Nothing runs here.").opacity(0.65)
            }
            Spacer(minLength: 8)
            legend
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { Rectangle().opacity(0.03) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("automations-panel")
    }

    @ViewBuilder private func details(_ mark: AutomationMark, run: AutomationRun?, node: AutomationNode?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(mark.job).font(.system(size: 15, weight: .bold)).textSelection(.enabled)
            if let run {
                Text(run.status == .running && run.asks == nil ? "Running for \(AutomationText.duration(run.seconds(now: now) ?? 0))" : AutomationText.result(run))
                    .font(.system(size: 12, weight: .medium)).toned(AutomationText.tone(run)).lineLimit(5)
            } else {
                Text("Planned").font(.system(size: 12, weight: .medium)).opacity(0.65)
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            Text(mark.start.formatted(Date.FormatStyle(locale: AutomationsCalendar.english).weekday(.wide).day().month(.abbreviated)) + ", " + AutomationText.clock(mark.start))
            if let run, run.status.isFinished, let seconds = run.seconds() {
                Text("Took \(AutomationText.duration(seconds)) · \(AutomationText.trigger(run))")
            } else if let run {
                Text(AutomationText.trigger(run))
            } else if let node {
                Text(AutomationText.capitalized(node.words))
            }
            let sameDay = marks.filter { $0.job == mark.job && Calendar.current.isDate($0.start, inSameDayAs: mark.start) }
            let ran = sameDay.filter { $0.state != .planned }
            if ran.count > 5 {
                Text("\(AutomationText.day(mark.start, now: now)): \(AutomationText.count(of: ran.count, failed: ran.count { $0.state == .failed }))")
            }
        }
        .font(.system(size: 12))
        .opacity(0.8)
        VStack(spacing: 6) { buttons(mark, run: run, node: node) }
    }

    @ViewBuilder private func buttons(_ mark: AutomationMark, run: AutomationRun?, node: AutomationNode?) -> some View {
        if let run {
            let hasSession = deeds.center.hasSession(run)
            if run.status.isFinished { button("Show Log", isPrimary: run.hasFailed) { deeds.place.log = run } }
            if !run.status.isFinished, !hasSession { button("Show Log", isPrimary: true) { deeds.place.log = run } }
            if node != nil {
                button("Open Terminal", isPrimary: hasSession && !run.status.isFinished) { deeds.openTerminal(run.id) }.toolTip(deeds.terminalTip(run.id))
                button("Ask in Chat") { deeds.ask(mark.job) }
            }
            if !run.status.isFinished {
                button("Stop") { deeds.perform(.cancel(run.id, force: false)) }
            } else if node != nil {
                button("Run Again") { deeds.perform(.run(mark.job, early: false)) }
            }
        } else if let node {
            // only the next time of a schedule can be taken early
            if node.next == mark.start {
                button("Run Now, Instead of \(AutomationText.clock(mark.start))", isPrimary: true) { deeds.perform(.run(mark.job, early: true)) }
            }
            button("Run Now") { deeds.perform(.run(mark.job, early: false)) }
            button("Open Terminal") { deeds.openTerminal(mark.job) }.toolTip(deeds.terminalTip(mark.job))
            button("Ask in Chat") { deeds.ask(mark.job) }
        }
    }

    private func button(_ title: String, isPrimary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(AutomationButtonStyle(kind: isPrimary ? .primary : .plain, isWide: true))
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 6) {
            AutomationHeading(period)
            ForEach(AutomationMark.State.allCases, id: \.self) { state in
                let color = AutomationColor.state(state)
                let shape = RoundedRectangle(cornerRadius: 2)
                HStack(spacing: 8) {
                    ZStack {
                        if let color {
                            shape.fill(color.opacity(0.24))
                            shape.strokeBorder(color.opacity(0.7))
                        } else {
                            shape.strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [2, 2])).opacity(0.5)
                        }
                    }
                    .frame(width: 12, height: 10)
                    Text(state.name)
                    Spacer(minLength: 0)
                    Text("\(marks.count { $0.state == state })").monospacedDigit().opacity(0.75)
                }
                .accessibilityElement(children: .combine)
            }
            Text("A block is at least 45 minutes tall, so that a short run can be read. A job that runs every 2 hours or more often is a line above the hours.")
                .font(.system(size: 11)).opacity(0.55).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
        .font(.system(size: 12))
    }
}

extension AutomationMark.State {
    var name: String {
        switch self {
        case .ok: "OK"
        case .failed: "Failed"
        case .running: "Running"
        case .planned: "Planned"
        }
    }
}
