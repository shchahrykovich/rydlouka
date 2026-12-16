import Foundation
import Testing
@testable import agtermCore

struct RowButtonTests {
    private func ids(_ change: RowButtonChange, _ own: [RowButton]? = nil) throws -> [String]? {
        try change.applied(to: own, on: .folder).get()?.map(\.id)
    }

    @Test func aFileWithAnUnknownButtonKeepsItsFoldersAndTheOtherButtons() throws {
        let json = """
        {"id":"\(UUID())","name":"work","sessions":[],"buttons":"broken","folders":[{"id":"\(UUID())","path":"/work/app","name":"app",
        "buttons":[{"id":"later"},{"id":"claude","image":"../../secret.png"},{"id":"tests","session":"make test"},7]}]}
        """
        let workspace = try JSONDecoder().decode(WorkspaceSnapshot.self, from: Data(json.utf8))
        #expect(workspace.buttons == nil)
        #expect(workspace.folders?.first?.buttons == [RowButton(.claude), RowButton(id: "tests", action: .session("make test"))])
    }

    @Test func aButtonGoesWhereItIsToldAndTheDefaultOrderIsNoOwnSet() throws {
        #expect(try ids(.move("open", .right)) == ["claude", "open", "terminal"])
        #expect(try ids(.move("terminal", .left)) == ["open", "terminal", "claude"])
        #expect(try ids(.move("open", .index(3))) == ["claude", "terminal", "open"])
        #expect(try ids(.move("open", .left)) == nil)
        let moved = try RowButtonChange.move("open", .last).applied(to: nil, on: .folder).get()
        #expect(try ids(.move("open", .first), moved) == nil)
        let none = try ["open", "claude", "terminal"].reduce([RowButton]?.none) { try RowButtonChange.remove($1).applied(to: $0, on: .folder).get() }
        #expect(none == [], "a row without buttons does not get the default ones back")
    }

    @Test func aLineRunsAsWrittenInAFolderWithAnyName() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("it's $HOME \(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", RowButtonLine.terminalCommand("false || printf '%s|' \"$PWD\" 'a  b'; printf end", in: folder.path, shell: "/bin/sh")]
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(output.hasSuffix(folder.path + "|a  b|end"))
    }
}
