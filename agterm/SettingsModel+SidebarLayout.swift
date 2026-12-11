import agtermCore
import Foundation

extension SettingsModel {
    /// What an unset layout means. The test schemes set the variable: their fixtures read sessions under workspaces.
    private static let defaultSidebarLayout = ProcessInfo.processInfo.environment["AGTERM_UITEST_SIDEBAR_LAYOUT"]
        .flatMap(SidebarLayout.init(rawValue:)) ?? AppSettings().effectiveSidebarLayout

    var sidebarLayout: SidebarLayout {
        settings.sidebarLayout == nil ? Self.defaultSidebarLayout : settings.effectiveSidebarLayout
    }
}
