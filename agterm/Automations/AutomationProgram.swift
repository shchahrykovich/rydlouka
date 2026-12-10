import agtermCore
import Foundation
import ServiceManagement

/// How the background program of the automations is started.
@MainActor
protocol AutomationProgram: AnyObject {
    /// Does nothing when it runs already.
    func start() throws
    /// Nothing answers although it was started.
    func startAgain() async throws
    /// The user has to turn it on in System Settings.
    var needsApproval: Bool { get }
}

enum AutomationPrograms {
    /// The service that launchd knows, in the bundle at `Contents/Library/LaunchAgents`.
    static let plist = "com.shchahrykovich.rydlouka.automations.plist"

    /// launchd runs one program for each user, so only the installed app on its own state has that one. A Debug build and an app on another
    /// state directory start a program that ends with them.
    @MainActor static func standard(state: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> any AutomationProgram {
        #if !DEBUG
        if (environment["AGTERM_STATE_DIR"] ?? "").isEmpty { return LaunchedAutomationProgram(service: SMAppService.agent(plistName: plist)) }
        #endif
        return OwnAutomationProgram(state: state)
    }
}

/// Runs at login and goes on while the app is closed.
@MainActor
final class LaunchedAutomationProgram: AutomationProgram {
    private let service: any LoginItemService

    init(service: any LoginItemService) { self.service = service }

    var needsApproval: Bool { service.status == .requiresApproval }

    func start() throws {
        if service.status != .enabled, service.status != .requiresApproval { try service.register() }
        guard service.status != .requiresApproval else {
            throw AutomationError("macOS does not let the automations run: turn on Rydlouka in System Settings › General › Login Items")
        }
    }

    /// launchd can still know the program of an app that was moved or replaced.
    func startAgain() async throws {
        guard service.status == .enabled else { return try start() }
        try? service.unregister()
        // launchd needs a moment to forget it
        try? await Task.sleep(for: .seconds(1))
        try start()
    }
}

/// Runs as long as this app.
@MainActor
final class OwnAutomationProgram: AutomationProgram {
    private let state: URL
    private var process: Process?
    let needsApproval = false

    init(state: URL) { self.state = state }

    func start() throws {
        guard process?.isRunning != true else { return }
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(AutomationPlace.program)")
        process.arguments = ["--state-dir", state.path, "--with-pid", String(getpid())]
        // a job must not take itself for a session of the terminal that started the app
        process.environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !["AGTERM_", "RYDLOUKA_", "GHOSTTY_", "CLAUDE"].contains { key.hasPrefix($0) }
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw AutomationError("the background program of the automations does not start: \(error.localizedDescription)") }
        self.process = process
    }

    func startAgain() throws { try start() }
}
