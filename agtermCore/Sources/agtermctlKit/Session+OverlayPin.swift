import ArgumentParser
import agtermCore

extension Session.Overlay {
    struct Pin: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move the session's page into a split pane, back over the session, or toggle between the two.",
            discussion: "Pinning puts the page in the pane that is not focused, making or showing the split, so the "
                + "other pane stays typable; unpinning undoes that. Prints pinned or unpinned; tree reads it as "
                + "htmlOverlays[].pinned.")
        @Argument(help: "on, off or toggle.") var mode: String = "toggle"
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            guard ControlToggleMode.parse(mode) != nil else { throw ValidationError("mode must be on, off or toggle") }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionOverlayPin, target: target.target, args: options.withWindow(ControlArgs(mode: mode)))
        }
    }
}
