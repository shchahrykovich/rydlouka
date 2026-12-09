import Foundation
import Testing
@testable import ClaudeUsage

struct TimelineScaleTests {
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test func aLongPauseIsShort() {
        // 100 s of work, 10000 s of nothing, 100 s of work, with pauses cut to 200 s
        let scale = TimelineScale([(at(0), at(60)), (at(40), at(100)), (at(10100), at(10200))], pause: 200)
        #expect(scale.place(at(0)) == 0)
        #expect(scale.place(at(100)) == 0.25)
        #expect(scale.place(at(5000)) == 0.75)
        #expect(scale.place(at(10100)) == 0.75)
        #expect(scale.place(at(10200)) == 1)
        #expect(scale.place(at(99999)) == 1)
        #expect(scale.place(at(-5)) == 0)
    }

    @Test func nothingToShow() {
        #expect(TimelineScale([], pause: 1).place(at(5)) == 0)
        #expect(TimelineScale([(at(1), at(1))], pause: 1).place(at(1)) == 0)
    }
}
