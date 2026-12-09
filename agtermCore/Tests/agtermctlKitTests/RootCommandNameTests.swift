import ArgumentParser
import Testing
import agtermCore
@testable import agtermctlKit

struct RootCommandNameTests {
    @Test func usageNamesTheForkCLI() {
        #expect(Agtermctl.helpMessage(columns: 200).contains("USAGE: rydloukactl <subcommand>"))
        #expect(Agtermctl.helpMessage(for: Workspace.Icon.self, columns: 200).contains("USAGE: rydloukactl workspace icon"))
    }
}
