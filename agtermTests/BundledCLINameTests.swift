import XCTest
import agtermCore

final class BundledCLINameTests: XCTestCase {
    func testTheForkCLINameLinksTheBundledCLI() throws {
        let macOS = try XCTUnwrap(Bundle.main.executableURL).deletingLastPathComponent()
        let link = macOS.appendingPathComponent(ForkBranding.cliName).path
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), "agtermctl")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: link))
    }
}
