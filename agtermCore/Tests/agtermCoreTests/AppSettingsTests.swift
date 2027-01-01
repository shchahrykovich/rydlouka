import Foundation
import Testing
@testable import agtermCore

struct AppSettingsTests {
    @Test func workspaceFolderTemplateKeepsTheNameInOneComponent() {
        var settings = AppSettings(workspaceFolderTemplate: "~/Projects/w/{workspace}")
        #expect(settings.workspaceDirectory(named: "slideshow agent", home: "/Users/me") == "/Users/me/Projects/w/slideshow agent")
        #expect(settings.workspaceDirectory(named: "../../etc", home: "/Users/me") == "/Users/me/Projects/w/..-..-etc")
        for name in ["..", ".", " ", ""] { #expect(settings.workspaceDirectory(named: name, home: "/Users/me") == nil) }
        settings.workspaceFolderTemplate = "/w"
        #expect(settings.workspaceDirectory(named: "a", home: "/Users/me") == "/w/a")
        for template in ["relative/{workspace}", " ", nil] {
            settings.workspaceFolderTemplate = template
            #expect(settings.workspaceDirectory(named: "a", home: "/Users/me") == nil)
        }
    }

    @Test func unknownInterfaceElementDecodesTolerantly() throws {
        // forward-compat rule: an unknown name is dropped from the resolved set and must not fail the
        // whole decode.
        let decoded = try JSONDecoder().decode(
            AppSettings.self,
            from: Data(#"{ "hiddenInterfaceElements": ["scratch", "teleporter"], "fontSize": 16 }"#.utf8))
        #expect(decoded.fontSize == 16)
        #expect(decoded.isInterfaceElementHidden(.scratch))
    }
}
