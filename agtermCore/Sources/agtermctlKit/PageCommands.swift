import ArgumentParser
import agtermCore

struct Page: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "How markdown and text pages look.",
        subcommands: [Style.self]
    )

    /// `agtermctl page style [--tone T] [--width W] [--font F] [--size S]`: no option reads the style. App-wide.
    struct Style: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Set or read the style of markdown and text pages (Settings > Pages).",
            discussion: "tone theme uses the terminal theme's colors; warm and paper replace them, on code files too. "
                + "width, font and size apply to markdown. Options left out keep their value; with none the style is printed."
        )
        @Option(help: "theme, warm or paper.") var tone: String?
        @Option(help: "narrow or wide: the markdown text column.") var width: String?
        @Option(help: "sans or serif.") var font: String?
        @Option(help: "small, medium or large: markdown body text.") var size: String?
        @OptionGroup var options: BasicOptions

        func validate() throws {
            try Self.check(tone, PageStyle.Tone.self, "tone")
            try Self.check(width, PageStyle.Width.self, "width")
            try Self.check(font, PageStyle.Font.self, "font")
            try Self.check(size, PageStyle.Size.self, "size")
        }

        private static func check<Part: RawRepresentable & CaseIterable>(_ value: String?, _: Part.Type, _ name: String) throws
            where Part.RawValue == String {
            guard let value, Part(rawValue: value) == nil else { return }
            throw ValidationError("\(name) must be \(Part.allCases.map(\.rawValue).joined(separator: ", "))")
        }

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs()
            args.pageStyle = ControlPageStyle(tone: tone, width: width, font: font, size: size)
            return ControlRequest(cmd: .pageStyle, args: args)
        }
    }
}
