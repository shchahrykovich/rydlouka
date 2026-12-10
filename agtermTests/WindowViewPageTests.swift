import SwiftUI
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class WindowViewPageTests: XCTestCase {
    func testThePageLeavesTheLineAboveItVisible() throws {
        let image = try picture(of: Text("x"))
        let line = try color(in: image, at: 20.5)
        XCTAssertGreaterThan(line.redComponent, 0.8)
        XCTAssertLessThan(line.greenComponent, 0.4, "the page covers the line")
    }

    func testAScrolledListStaysBelowTheTitleBar() throws {
        let image = try picture(of: ScrollView { Rectangle().fill(Color(.sRGB, red: 0, green: 0, blue: 1)).frame(height: 600) }
            .defaultScrollAnchor(.bottom))
        XCTAssertGreaterThan(try color(in: image, at: 100).blueComponent, 0.8)
        for height in [5.0, 15, 20.5] {
            let above = try color(in: image, at: height)
            XCTAssertFalse(above.alphaComponent > 0.1 && above.blueComponent > 0.5, "the list is drawn at \(height)")
        }
    }

    private func color(in image: NSBitmapImageRep, at height: CGFloat) throws -> NSColor {
        let scale = CGFloat(image.pixelsHigh) / 120
        return try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: Int(height * scale))?.usingColorSpace(.sRGB))
    }

    /// The rows of the app's window: a title row lower than the safe area, a red line, the page.
    private func picture(of content: some View) throws -> NSBitmapImageRep {
        let page = VStack(spacing: 0) {
            Rectangle().fill(Color(.sRGB, red: 1, green: 0, blue: 0)).frame(height: 1)
            Color.clear.overlay {
                WindowViewPage(view: .folder, chromeText: .black, terminalColor: Color(.sRGB, red: 1, green: 1, blue: 1),
                               keyboardFree: false, onClose: {}, content: { content })
            }
        }
        .padding(.top, 20)
        .ignoresSafeArea(.container, edges: .top)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: page)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.safeAreaInsets.top, 21)

        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }
}
