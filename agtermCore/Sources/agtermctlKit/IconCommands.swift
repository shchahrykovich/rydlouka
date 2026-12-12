import ArgumentParser
import Foundation
import IconImage
import agtermCore

/// IconRequest is the shared parse of `session icon` and `workspace icon`.
struct IconRequestOptions: ParsableArguments {
    @Argument(help: "set or clear.") var mode: String
    @Argument(help: "With set: an SVG or PNG file, or - for standard input.") var file: String?
    @Option(name: .long, help: "The row state the image is for: normal, or marked (also flagged / focused). A set defaults to normal; a clear to both.")
    var state: String?
    @Option(name: .long, help: "light or dark: the theme the image is for. Omitted: both.") var theme: String?
    /// data is the image inline, base64: how a remote window forwards a set.
    @Option(name: .long, help: .hidden) var data: String?

    func validate() throws {
        switch mode {
        case "set":
            guard (file == nil) != (data == nil) else { throw ValidationError("icon set takes one image file (or - for stdin)") }
        case "clear":
            guard file == nil, data == nil else { throw ValidationError("icon clear takes no image") }
        default:
            throw ValidationError("mode must be set or clear")
        }
        if let state, Self.state(state) == nil { throw ValidationError("--state must be normal or marked") }
        if let theme, !ControlIconUpdate.themes.contains(theme) { throw ValidationError("--theme must be light or dark") }
    }

    static func state(_ value: String) -> String? {
        switch value {
        case "normal": "normal"
        case "marked", "flagged", "focused": "marked"
        default: nil
        }
    }

    func args(stdin: () -> Data = { FileHandle.standardInput.readDataToEndOfFile() }) throws -> ControlArgs {
        var args = ControlArgs(mode: mode)
        args.iconState = state.flatMap(Self.state)
        args.iconTheme = theme
        if mode == "set" {
            if let data {
                args.iconData = data
            } else if let file {
                args.iconData = try Self.image(file, stdin: stdin).base64EncodedString()
            }
        }
        return args
    }

    /// The image of a file, or of the standard input for -, scaled down to what an icon may be.
    static func image(_ file: String, stdin: () -> Data = { FileHandle.standardInput.readDataToEndOfFile() }) throws -> Data {
        let image = IconImage.fitted(file == "-" ? stdin() : try read(file), maxPixels: RowIconFormat.maxPixels, maxBytes: RowIconFormat.maxBytes)
        if case .failure(let rejection) = RowIconFormat.detect(image) { throw ValidationError(rejection.message) }
        return image
    }

    private static func read(_ path: String) throws -> Data {
        do {
            return try Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        } catch {
            throw ValidationError("cannot read \(path): \(error.localizedDescription)")
        }
    }
}

extension Session {
    struct Icon: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Set or clear a session's own sidebar icon (SVG or PNG); it replaces the built-in glyph.",
            discussion: """
            session icon set robot.svg                     the icon in both themes
            session icon set moon.svg --theme dark         a dark-theme image
            session icon set star.svg --state flagged      the image while the session is flagged
            cat icon.svg | session icon set -              read the image from standard input
            session icon clear                             back to the built-in glyph

            An SVG has at most 32 KB; a larger PNG is scaled down. Persists across a relaunch; read back as the tree's icon.
            """)
        @OptionGroup var icon: IconRequestOptions
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions

        func makeRequest() throws -> ControlRequest {
            operation.stamp(ControlRequest(cmd: .sessionIcon, target: target.target, args: options.withWindow(try icon.args())))
        }
    }
}

extension Workspace {
    struct Icon: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Set or clear a workspace's own sidebar icon (SVG or PNG); it replaces the grid glyph.",
            discussion: """
            workspace icon set rocket.svg --target <id>
            workspace icon set rocket-lit.svg --state focused --target <id>
            workspace icon clear --target <id>

            --state focused is the image while the workspace is in the focus set. An SVG has at most 32 KB; a larger PNG is
            scaled down. Persists across a relaunch; read back as the workspace node's icon.
            """)
        @OptionGroup var icon: IconRequestOptions
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions

        func makeRequest() throws -> ControlRequest {
            operation.stamp(ControlRequest(cmd: .workspaceIcon, target: target.target, args: options.withWindow(try icon.args())))
        }
    }
}

/// IconCommand reads the row icon images a host keeps: how a remote window fetches the ones its rows name.
struct IconCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "icon", abstract: "Row icon images.", subcommands: [Get.self])

    struct Get: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print one row icon image as base64, by the name the tree's icon lists.")
        @Argument(help: "The image name, as in the tree's icon.") var name: String
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs()
            args.icon = name
            return ControlRequest(cmd: .iconGet, args: options.withWindow(args))
        }
    }
}
