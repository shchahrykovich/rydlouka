import Testing
@testable import agtermCore

struct TextDimmingTests {
    private let white = TextDimming.RGB(red: 1, green: 1, blue: 1)
    private let black = TextDimming.RGB(red: 0, green: 0, blue: 0)

    @Test func contrastIsTheOneOfWCAG() {
        #expect(abs(TextDimming.contrast(white, black) - 21) < 0.001)
        #expect(TextDimming.contrast(white, white) == 1)
    }

    @Test func textThatStaysReadableKeepsTheWantedOpacity() {
        #expect(TextDimming.opacity(0.6, of: white, on: black) == 0.6)
    }

    @Test func aThemeOfLowContrastFadesLessOrNotAtAll() {
        let grey = TextDimming.RGB(red: 0.55, green: 0.55, blue: 0.55)
        let raised = TextDimming.opacity(0.6, of: grey, on: black)
        #expect(raised > 0.6 && raised < 1)
        let dim = TextDimming.RGB(red: 0.3, green: 0.3, blue: 0.3)
        #expect(TextDimming.opacity(0.6, of: dim, on: black) == 1)
    }
}
