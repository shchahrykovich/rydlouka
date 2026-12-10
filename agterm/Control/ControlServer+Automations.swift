import agtermCore
import Foundation

/// `automation.*`: the jobs on a timer, which a program in the background runs. All but the session of a run go on to it.
extension ControlServer {
    func installAutomations(state: URL) {
        let center = AutomationCenter(directory: state)
        center.onEvents = { [weak self] in $0.forEach { self?.library.emitAppEvent($0) } }
        center.onMessages = { [weak actions] messages in actions?.chatCenter?.post(messages) ?? false }
        actions.chatCenter?.automations = { [weak center] in center?.snapshot }
        actions.automations = center
        center.startIfNeeded()
    }

    func perform(_ command: AutomationCommand) async -> ControlResponse {
        guard let center = actions.automations else { return ControlResponse(ok: false, error: "the automations are not available") }
        guard case .session(let target) = command else { return await center.perform(command) }
        do {
            return ControlResponse(ok: true, result: ControlResult(id: try actions.openTerminal(target).uuidString))
        } catch {
            return ControlResponse(ok: false, error: error.localizedDescription)
        }
    }
}
