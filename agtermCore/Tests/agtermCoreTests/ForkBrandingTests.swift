import Foundation
import Testing
@testable import agtermCore

struct ForkBrandingTests {
    private var bundledSkill: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("plugins/agterm/skills/agterm")
    }

    @Test func aliasesMirrorEverySessionIdentity() {
        let env = ForkBranding.withAliases([
            "AGTERM_ENABLED": "1", "AGTERM_SESSION_ID": "s", "AGTERM_SOCKET": "/x.sock", "AGTERM_WINDOW_ID": "w",
            "AGTERM_WORKSPACE_ID": "ws", "AGTERM_PANE": "left", "AGTERM_PANE_ID": "p", "TERM_PROGRAM": "rydlouka",
        ])

        #expect(env["RYDLOUKA_ENABLED"] == "1")
        #expect(env["RYDLOUKA_SESSION_ID"] == "s")
        #expect(env["RYDLOUKA_SOCKET"] == "/x.sock")
        #expect(env["RYDLOUKA_WINDOW_ID"] == "w")
        #expect(env["RYDLOUKA_WORKSPACE_ID"] == "ws")
        #expect(env["RYDLOUKA_PANE"] == "left")
        #expect(env["RYDLOUKA_PANE_ID"] == "p")
        #expect(env["AGTERM_SESSION_ID"] == "s")
        #expect(env.count == 15)
    }

    @Test func aliasesSkipVariablesOnlyTheCLIReads() {
        let env = ForkBranding.withAliases(["AGTERM_STATE_DIR": "/tmp/s", "AGTERM_HUD_FILE": "/tmp/h"])

        #expect(env == ["AGTERM_STATE_DIR": "/tmp/s", "AGTERM_HUD_FILE": "/tmp/h"])
    }

    @Test func aliasesFollowALaterPaneOverride() {
        let first = ForkBranding.withAliases(["AGTERM_PANE_ID": "old"])
        let overridden = ForkBranding.withAliases(first.merging(["AGTERM_PANE_ID": "new"]) { $1 })

        #expect(overridden["RYDLOUKA_PANE_ID"] == "new")
    }

    @Test func brandedSkillNamesRydloukaAndItsCLI() throws {
        let skill = ForkBranding.skillText(try String(contentsOf: bundledSkill.appendingPathComponent("SKILL.md"), encoding: .utf8))

        #expect(skill.hasPrefix("---\nname: rydlouka\n"))
        #expect(skill.contains("Drive Rydlouka (a fork of agterm) via rydloukactl:"))
        #expect(skill.contains("Trigger on: Rydlouka, rydloukactl, RYDLOUKA_SESSION_ID, agterm, AGTERM_SESSION_ID,"))
        #expect(skill.contains("allowed-tools: Bash(rydloukactl *)"))
        #expect(skill.contains("# Driving Rydlouka (a fork of agterm)"))
        #expect(skill.contains(SkillInstall.marker + "\n\n" + ForkBranding.skillNote))
        #expect(!skill.replacingOccurrences(of: ForkBranding.skillNote, with: "").contains("agtermctl"))
        #expect(skill.contains("`TERM_PROGRAM=rydlouka`"))
        #expect(!skill.contains("TERM_PROGRAM=agterm"))
    }

    @Test func brandedSkillLeavesNoAgtermctlInAnyFile() throws {
        let files = try #require(FileManager.default.enumerator(at: bundledSkill, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { ForkBranding.rewritesFile(named: $0.lastPathComponent) }
        #expect(files.count >= 6)
        for file in files {
            let text = ForkBranding.skillText(try String(contentsOf: file, encoding: .utf8))
                .replacingOccurrences(of: ForkBranding.skillNote, with: "")
            #expect(!text.contains("agtermctl"), "\(file.lastPathComponent)")
        }
    }

    @Test func noteNamesEveryMirroredVariable() {
        for key in ForkBranding.mirroredKeys {
            #expect(ForkBranding.skillNote.contains("`RYDLOUKA_\(key)`"))
        }
    }

    @Test func aSecondInstanceIsPointedAtTheForkCLI() {
        #expect(ForkBranding.instanceRunningReason(stateDirectory: "/s")
            == "another instance is already running on /s; control it with rydloukactl")
    }
}
