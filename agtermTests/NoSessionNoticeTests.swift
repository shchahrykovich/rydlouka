import AppKit
import SwiftUI
import XCTest
@testable import agterm

@MainActor
final class NoSessionNoticeTests: XCTestCase {
    func testTheTextIsReadableWhenTheTerminalThemeAndMacOSDiffer() throws {
        XCTAssertGreaterThan(try contrast(text: .white, terminal: .black, system: .light), 0.5)
        XCTAssertGreaterThan(try contrast(text: .black, terminal: .white, system: .dark), 0.5)
    }

    /// The largest difference of a pixel's brightness from the terminal's background.
    private func contrast(text: Color, terminal: Color, system: ColorScheme) throws -> CGFloat {
        let view = NoSessionNotice(chromeText: text).padding(10).background(terminal).environment(\.colorScheme, system)
        let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        func brightness(_ x: Int, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).brightnessComponent
        }
        let background = try brightness(1, 1)
        var largest: CGFloat = 0
        for x in 0 ..< bitmap.pixelsWide {
            for y in 0 ..< bitmap.pixelsHigh { largest = max(largest, abs(try brightness(x, y) - background)) }
        }
        return largest
    }
}
