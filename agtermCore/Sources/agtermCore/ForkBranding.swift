import Foundation

/// What an agent inside a session sees under the fork's name. The code, the bundled skill source and the
/// `AGTERM_*` contract keep agterm's names so upstream merges stay clean; the fork's names are added here,
/// at spawn and at skill install time.
public enum ForkBranding {
    /// The PATH name of the bundled `agtermctl`, as the Homebrew cask and Help ▸ Install Command Line Tool link it.
    public static let cliName = "rydloukactl"
    /// The installed skill's directory and `name:`. A separately installed agterm.app keeps its own `agterm` skill.
    public static let skillName = "rydlouka"
    /// Who answers in the chats; `@rydlouka` calls her.
    public static let assistantName = "Rydlouka"
    public static let termProgram = "rydlouka"

    /// The session identities also exported as `RYDLOUKA_*`. Variables only the CLI or the app reads
    /// (`AGTERM_STATE_DIR`, `AGTERM_HUD_FILE`) are not mirrored: a `RYDLOUKA_` spelling of those would do nothing.
    static let mirroredKeys = ["ENABLED", "SESSION_ID", "SOCKET", "WINDOW_ID", "WORKSPACE_ID", "PANE", "PANE_ID"]

    /// Applied again at the final spawn point, so an `AGTERM_*` value overridden after the builder ran wins.
    public static func withAliases(_ environment: [String: String]) -> [String: String] {
        var result = environment
        for key in mirroredKeys {
            if let value = environment["AGTERM_" + key] { result["RYDLOUKA_" + key] = value }
        }
        return result
    }

    /// Why a second launch on a held state directory exits; it names the CLI an agent should reach for.
    public static func instanceRunningReason(stateDirectory path: String) -> String {
        "another instance is already running on \(path); control it with \(cliName)"
    }

    static let skillNote = """
    > **Rydlouka is a fork of agterm.** Rydlouka is the new name of the same terminal: everything this skill says \
    about agterm applies to Rydlouka.
    >
    > - Its CLI is `\(cliName)`, and every command here uses that name. An `agtermctl` on PATH belongs to a \
    separately installed agterm.app and controls that app, not this one.
    > - Each shell has \(mirroredKeys.map { "`RYDLOUKA_\($0)`" }.joined(separator: ", ")), with the same values \
    as the `AGTERM_*` variables this skill names. Either spelling works.
    > - The default state directory is `~/Library/Application Support/rydlouka`. `AGTERM_STATE_DIR`, \
    `~/.config/agterm`, the hook scripts and `agterm://` links keep the agterm name.
    """

    private static let frontMatterEdits = [
        ("name: agterm\n", "name: \(skillName)\n"),
        ("Drive agterm via \(cliName):", "Drive Rydlouka (a fork of agterm) via \(cliName):"),
        ("Trigger on: agterm, \(cliName), AGTERM_SESSION_ID,",
         "Trigger on: Rydlouka, \(cliName), RYDLOUKA_SESSION_ID, agterm, AGTERM_SESSION_ID,"),
        ("\n# Driving agterm\n", "\n# Driving Rydlouka (a fork of agterm)\n"),
        (SkillInstall.marker + "\n", SkillInstall.marker + "\n\n" + skillNote + "\n"),
    ]

    /// The CLI rename runs first so the note's own `agtermctl` survives. Each edit replaces its first occurrence
    /// only; `ForkBrandingTests` fails when an upstream rewording leaves an anchor unmatched.
    public static func skillText(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "agtermctl", with: cliName)
            .replacingOccurrences(of: "TERM_PROGRAM=agterm", with: "TERM_PROGRAM=\(termProgram)")
        for (anchor, replacement) in frontMatterEdits {
            if let range = text.range(of: anchor) { text.replaceSubrange(range, with: replacement) }
        }
        return text
    }

    public static func rewritesFile(named name: String) -> Bool {
        name.hasSuffix(".md") || name.hasSuffix(".sh")
    }

    /// Rewrites an installed copy of the bundled skill in place.
    public static func brandSkill(at directory: URL) throws {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return }
        for case let file as URL in files where rewritesFile(named: file.lastPathComponent) {
            let text = try String(contentsOf: file, encoding: .utf8)
            try skillText(text).write(to: file, atomically: false, encoding: .utf8) // in place, keeping a script's mode
        }
    }
}
