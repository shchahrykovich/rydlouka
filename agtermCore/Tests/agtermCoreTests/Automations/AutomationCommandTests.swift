import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AutomationCommandTests {
    private let job = AutomationJob(id: "digest", schedule: "0 9 * * *", kind: .claude, prompt: "Sum up the news", dir: "/work")

    private var commands: [AutomationCommand] {
        [.list, .get("a"), .add(job, replace: true), .add(job, replace: false), .remove("a"), .enable("a", false), .run("a", early: true),
         .run("a", early: false), .cancel("a.1", force: true), .runs(job: nil, limit: 50), .runs(job: "a", limit: 3), .log("a.1", limit: 100),
         .preview("@daily", count: 5), .status, .set(paused: true, maxConcurrent: 3, logBudget: nil), .secrets,
         .setSecret("token", value: "v", description: nil), .removeSecret("token"), .message(run: "a.1", text: "done"),
         .report(run: "a.1", .init(failed: true, note: "why")), .report(run: "a.1", .init(failed: false)), .session(run: "a.1"),
         .icon("a", RowIconRequest(image: Data(#"<svg xmlns="http://www.w3.org/2000/svg"/>"#.utf8), dark: true)), .icon("a", RowIconRequest(image: nil)), .folder("a", "Books"), .folder("a", nil)]
    }

    @Test func everyCommandSurvivesTheWire() async throws {
        let mock = MockControlActions()
        for command in commands {
            let request = try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(command.request))
            #expect(await ControlDispatcher(actions: mock).dispatch(request)?.ok == true)
        }
        #expect(mock.calls == commands.map { .automation($0) })
        #expect(Set(commands.map(\.request.cmd)) == Set(AutomationCommand.all))
    }

    @Test(arguments: [
        (Command.automationGet, "automation.get requires a job"),
        (.automationLog, "automation.log requires a run"),
        (.automationAdd, "automation.add requires a job"),
        (.automationEnable, "automation.enable requires on or off"),
        (.automationPreview, "automation.preview requires a schedule"),
        (.automationSet, "automation.set requires a setting"),
        (.automationSecretSet, "automation.secret.set requires a value or a description"),
        (.automationReport, "automation.report requires success or error"),
    ])
    func aMissingArgumentIsNamed(command: Command, error: String) async {
        let reply = await ControlDispatcher(actions: MockControlActions()).dispatch(ControlRequest(cmd: command))
        #expect(reply?.error == error)
    }

    @Test func limitsAndTextsAreChecked() async {
        func error(_ command: Command, _ change: (inout AutomationArgs) -> Void) async -> String? {
            var (args, inner) = (ControlArgs(), AutomationArgs())
            change(&inner)
            args.automation = inner
            return await ControlDispatcher(actions: MockControlActions()).dispatch(ControlRequest(cmd: command, target: "a.1", args: args))?.error
        }
        #expect(await error(.automationRuns) { $0.limit = 0 } == "automation.runs takes a limit of 1 to 5000")
        #expect(await error(.automationMessage) { $0.text = " " } == "the message is empty")
        #expect(await error(.automationMessage) { $0.text = String(repeating: "a", count: 2001) }?.contains("at most 2000") == true)
        #expect(await error(.automationReport) { ($0.failed, $0.text) = (true, String(repeating: "a", count: 501)) }?.contains("at most 500") == true)
    }
}
