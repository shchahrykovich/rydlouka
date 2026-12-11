import Foundation
import Testing
@testable import agtermCore

struct DebugStateDirectoryTests {
    static let live = URL(fileURLWithPath: "/Users/me/Library/Application Support/rydlouka", isDirectory: true)

    @Test func anUnisolatedLaunchAdoptsASiblingOfTheLiveDirectory() {
        #expect(DebugStateDirectory.adopted(environment: [:], liveDirectory: Self.live)
            == "/Users/me/Library/Application Support/rydlouka-debug")
        #expect(DebugStateDirectory.adopted(environment: ["AGTERM_STATE_DIR": ""], liveDirectory: Self.live)
            == "/Users/me/Library/Application Support/rydlouka-debug")
    }
}
