import Testing
@testable import agtermctlKit

struct OpeningProgramTests {
    private typealias Process = OpeningProgram.Process

    @Test func theAgentIsFoundAndAScriptInFrontIsNot() {
        // shell 2 runs the agent 3 in front, whose tool shell 4 has no terminal
        let agent: [Int32: Process] = [2: .init(parent: 1, group: 2, foreground: 3), 3: .init(parent: 2, group: 3, foreground: 3),
                                       4: .init(parent: 3, group: 4, foreground: 0), 5: .init(parent: 4, group: 4, foreground: 0)]
        #expect(OpeningProgram.pid(from: 5) { agent[$0] } == 3)
        // a tool with a terminal of its own, in which the command is in front
        var ownTerminal = agent
        ownTerminal[4] = .init(parent: 3, group: 4, foreground: 4)
        ownTerminal[5] = .init(parent: 4, group: 4, foreground: 4)
        #expect(OpeningProgram.pid(from: 5) { ownTerminal[$0] } == 3)
        // the user's script 3 runs the command from the shell's prompt
        let script: [Int32: Process] = [2: .init(parent: 1, group: 2, foreground: 3), 3: .init(parent: 2, group: 3, foreground: 3),
                                        5: .init(parent: 3, group: 3, foreground: 3)]
        #expect(OpeningProgram.pid(from: 5) { script[$0] } == nil)
    }
}
