import ArgumentParser
import agtermCore

extension Session.Overlay {
    struct Diff: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show what changed in the folder page's file, show the file again, or toggle between the two.",
            discussion: "Acts on a page opened with overlay open --folder or the Files action, in a git repository. Changes are "
                + "counted from where the branch left the main one, uncommitted work included. Prints the state left behind, on or "
                + "off; tree reads it as htmlOverlays[].fileTree.diff, with what it compares with in base.")
        @Argument(help: "on, off or toggle.") var mode: String
        @Option(name: .long, help: "The pane overlay holding the page (primary/left/top or split/right/bottom).")
        var pane: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            guard ControlToggleMode.parse(mode) != nil else { throw ValidationError("mode must be on, off or toggle") }
            try Session.Overlay.validatePane(pane)
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionOverlayDiff, target: target.target, args: options.withWindow(ControlArgs(mode: mode, pane: pane)))
        }
    }
}

extension Session.Overlay {
    struct Sizes: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show how much space the folder page's folders take on disk, show the files again, or toggle between the two.",
            discussion: "Acts on a page opened with overlay open --folder or the Files action. The space is counted once and again on "
                + "Count Again. Prints the state left behind, on or off; tree reads it as htmlOverlays[].fileTree.sizes.")
        @Argument(help: "on, off or toggle.") var mode: String
        @Option(name: .long, help: "The pane overlay holding the page (primary/left/top or split/right/bottom).")
        var pane: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            guard ControlToggleMode.parse(mode) != nil else { throw ValidationError("mode must be on, off or toggle") }
            try Session.Overlay.validatePane(pane)
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionOverlaySizes, target: target.target, args: options.withWindow(ControlArgs(mode: mode, pane: pane)))
        }
    }
}

extension Session.Overlay {
    struct History: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the commits of the folder page's folder, show the files again, or toggle between the two.",
            discussion: "Acts on a page opened with overlay open --folder or the Files action, in a git repository. It only shows the "
                + "history and changes nothing in the repository. Prints the state left behind, on or off; tree reads it as "
                + "htmlOverlays[].fileTree.history, with the picked commit in commit, the file in historyFile and the view in historyView.")
        @Argument(help: "on, off or toggle.") var mode: String
        @Option(name: .long, help: "With on: the commit to pick, its hash or 'uncommitted' for the changes not committed yet.")
        var commit: String?
        @Option(name: .long, help: "With on: show only the commits that changed this file, a path inside the folder.")
        var file: String?
        @Option(name: .long, help: "With on: 'all' shows the commit's files one under another, 'one' a file beside their list.")
        var view: String?
        @Option(name: .long, help: "The pane overlay holding the page (primary/left/top or split/right/bottom).")
        var pane: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            guard let mode = ControlToggleMode.parse(mode) else { throw ValidationError("mode must be on, off or toggle") }
            guard mode == .on || commit == nil && file == nil && view == nil else { throw ValidationError("--commit, --file and --view need on") }
            guard view.map({ FolderHistoryView(rawValue: $0) != nil }) ?? true else { throw ValidationError("--view must be one or all") }
            guard file == nil || view != "all" else { throw ValidationError("--view all shows the files of a commit, and --file limits it to one") }
            try Session.Overlay.validatePane(pane)
        }

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs(mode: mode, pane: pane, path: file)
            args.commit = commit
            args.view = view
            return ControlRequest(cmd: .sessionOverlayHistory, target: target.target, args: options.withWindow(args))
        }
    }
}
