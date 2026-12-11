import Foundation
import Testing
@testable import agtermCore

struct SkillInstallTests {
    // the repo root, four levels up from agtermCore/Tests/agtermCoreTests/<this file>
    private var repository: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func json(_ relative: String) throws -> [String: Any] {
        let data = try Data(contentsOf: repository.appendingPathComponent(relative))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // #631: pi warns when the bundled description exceeds 1024 characters
    @Test func bundledSkillDescriptionFitsTheSpecLimit() throws {
        let skill = try String(contentsOf: repository.appendingPathComponent("plugins/agterm/skills/agterm/SKILL.md"),
                               encoding: .utf8)
        let lines = skill.components(separatedBy: "\n")
        #expect(lines.first == "---")
        let frontmatter = lines.dropFirst().prefix { $0 != "---" }
        let header = try #require(frontmatter.firstIndex(of: "description: >"), "description is no longer a folded block")
        let block = frontmatter[(header + 1)...].prefix { $0.hasPrefix(" ") || $0.trimmingCharacters(in: .whitespaces).isEmpty }
        #expect(!block.isEmpty)
        #expect(block.allSatisfy { $0.hasPrefix("  ") && !$0.dropFirst(2).isEmpty && !$0.dropFirst(2).hasPrefix(" ") },
                "description block holds a blank or unevenly indented line")
        let description = block.map { $0.dropFirst(2) }.joined(separator: " ") + "\n"
        #expect(description.utf16.count <= 1024, "description is \(description.utf16.count) characters")
    }

    @Test func marketplacesPointAtThePluginRootAndAgreeOnVersion() throws {
        let claudeMarketplace = try json(".claude-plugin/marketplace.json")
        let claudeEntries = try #require(claudeMarketplace["plugins"] as? [[String: Any]])
        let claudeEntry = try #require(claudeEntries.first)
        #expect(claudeEntry["source"] as? String == "./plugins/agterm")

        // codex's marketplace manifest lives at .agents/plugins/, NOT alongside .codex-plugin/, and takes
        // a source object rather than a bare path
        let codexMarketplace = try json(".agents/plugins/marketplace.json")
        let codexEntries = try #require(codexMarketplace["plugins"] as? [[String: Any]])
        let codexSource = try #require(codexEntries.first?["source"] as? [String: Any])
        #expect(codexSource["source"] as? String == "local")
        #expect(codexSource["path"] as? String == "./plugins/agterm")

        // the plugin managers key their install cache on the manifest version, so bumping one and not the
        // other leaves an agent pinned to a stale skill
        let version = try #require(claudeEntry["version"] as? String)
        #expect(try json("plugins/agterm/.claude-plugin/plugin.json")["version"] as? String == version)
        #expect(try json("plugins/agterm/.codex-plugin/plugin.json")["version"] as? String == version)
    }

    @Test func refusesOverwriteOfDirectoryWithoutSkillFile() {
        #expect(SkillInstall.mayOverwrite(directoryExists: true, existingSKILL: nil) == false)
    }

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("skill-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @Test func installLeavesAForeignSkillAlone() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let foreign = home.appendingPathComponent(".claude/skills/agterm")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        try "mine".write(to: foreign.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let report = try SkillInstall.install(source: repository.appendingPathComponent("plugins/agterm/skills/agterm"), home: home)

        #expect(report.installed.isEmpty)
        #expect(report.skipped.map(\.agent) == ["Claude Code"])
        #expect(try String(contentsOf: foreign.appendingPathComponent("SKILL.md"), encoding: .utf8) == "mine")
    }

    @Test func brandedInstallWritesTheRydloukaSkill() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let source = repository.appendingPathComponent("plugins/agterm/skills/agterm")

        let report = try SkillInstall.install(source: source, home: home, codexHome: nil, branded: true)

        let directory = home.appendingPathComponent(".claude/skills/rydlouka")
        #expect(report.installed == [.init(agent: "Claude Code", skillDirectory: directory.path)])
        let skill = try String(contentsOf: directory.appendingPathComponent("SKILL.md"), encoding: .utf8)
        #expect(skill.hasPrefix("---\nname: rydlouka\n"))
        #expect(skill.contains(SkillInstall.marker))
        let script = try String(contentsOf: directory.appendingPathComponent("scripts/show-image.sh"), encoding: .utf8)
        #expect(script.contains("command -v rydloukactl"))
        #expect(FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("scripts/show-image.sh").path))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/agterm").path))
        let repeated = try SkillInstall.install(source: source, home: home, codexHome: nil, branded: true)
        #expect(repeated.installed == report.installed)
    }
}
