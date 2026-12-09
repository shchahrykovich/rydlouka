import Testing
@testable import agtermCore

struct StatusBarItemTests {
    @Test func everyItemHasOnePlacement() {
        let placed = StatusBarItem.items(at: .leading) + StatusBarItem.items(at: .trailing)
        #expect(Set(placed) == Set(StatusBarItem.allCases))
        #expect(placed.count == StatusBarItem.allCases.count)
    }

    @Test func theSessionCountSitsAtTheTrailingEnd() {
        #expect(StatusBarItem.items(at: .trailing) == [.sessionCount])
        #expect(StatusBarItem.items(at: .leading).isEmpty)
    }

    @Test func theSessionCountLabelIsSingularOnlyForOne() {
        #expect(StatusBarItem.sessionCountLabel(0) == "0 sessions")
        #expect(StatusBarItem.sessionCountLabel(1) == "1 session")
        #expect(StatusBarItem.sessionCountLabel(12) == "12 sessions")
    }
}
