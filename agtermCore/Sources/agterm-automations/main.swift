import AutomationsRuntime
import Foundation
import agtermCore

// the place of the installed app: launchd starts this program without arguments
let standard = URL.applicationSupportDirectory.appendingPathComponent(AppIdentity.stateDirectoryName, isDirectory: true)
guard let options = AutomationHost.Options(Array(CommandLine.arguments.dropFirst()), standard: standard) else {
    FileHandle.standardError.write(Data("usage: agterm-automations [--state-dir PATH] [--with-pid PID]\n".utf8))
    exit(2)
}
do {
    try AutomationHost.run(options)
} catch {
    FileHandle.standardError.write(Data("agterm-automations: \(error.localizedDescription)\n".utf8))
    exit(1)
}
