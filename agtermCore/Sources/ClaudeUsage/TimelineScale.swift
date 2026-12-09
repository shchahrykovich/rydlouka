import Foundation

/// Places the moments of a session on a line from 0 to 1. A pause longer than `pause` seconds takes as much room as
/// `pause`, or the work of a session left open for days would be too narrow to see.
public struct TimelineScale: Equatable, Sendable {
    private struct Span: Equatable {
        var start: Date
        var end: Date
        /// Seconds of shown time before this span.
        var before: TimeInterval
    }

    private let spans: [Span]
    private let length: TimeInterval
    private let pause: TimeInterval

    public init(_ detail: SessionDetail, pause: TimeInterval = 300) {
        self.init(detail.lanes.flatMap(\.events).map { ($0.start, $0.end) }, pause: pause)
    }

    init(_ events: [(start: Date, end: Date)], pause: TimeInterval) {
        var spans: [Span] = []
        for event in events.sorted(by: { $0.start < $1.start }) {
            if let last = spans.last, event.start.timeIntervalSince(last.end) <= pause {
                spans[spans.count - 1].end = max(last.end, event.end)
            } else {
                let before = spans.last.map { $0.before + $0.end.timeIntervalSince($0.start) + pause } ?? 0
                spans.append(Span(start: event.start, end: max(event.start, event.end), before: before))
            }
        }
        self.spans = spans
        self.pause = pause
        length = spans.last.map { $0.before + $0.end.timeIntervalSince($0.start) } ?? 0
    }

    public func place(_ date: Date) -> Double {
        guard length > 0, let i = spans.lastIndex(where: { $0.start <= date }) else { return 0 }
        let inside = spans[i].end.timeIntervalSince(spans[i].start)
        let after = date.timeIntervalSince(spans[i].end)
        let shown = after <= 0 ? date.timeIntervalSince(spans[i].start) : inside + min(after, pause)
        return min(1, (spans[i].before + shown) / length)
    }
}
