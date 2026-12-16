import Foundation
import Testing
@testable import agtermCore

@Suite struct SshProgramTests {
    @Test func theChosenSshRunsAndTheSystemOneTakesOverWhenItIsGone() throws {
        let files = FileManager.default
        let state = files.temporaryDirectory.appendingPathComponent("ssh program \(UUID().uuidString)")
        defer { try? files.removeItem(at: state) }
        func program(_ folder: String) throws -> String {
            let directory = state.appendingPathComponent(folder)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("ssh").path
            files.createFile(atPath: file, contents: Data("#!/bin/sh\necho \(folder)\n".utf8), attributes: [.posixPermissions: 0o755])
            return file
        }
        let chosen = try program("chosen"), system = try program("system")
        let path = SshProgram.path(URL(fileURLWithPath: system).deletingLastPathComponent().path + ":/usr/bin:/bin", in: state)
        func runs() throws -> String {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["ssh"]
            process.environment = ["PATH": path]
            process.standardOutput = output
            try process.run()
            process.waitUntilExit()
            return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        #expect(try runs() == "system")
        try SshProgram.choose(chosen, in: state)
        #expect(try runs() == "chosen")
        try files.removeItem(atPath: chosen)
        #expect(try runs() == "system")
        try SshProgram.choose(nil, in: state)
        #expect(try runs() == "system")
    }
}
