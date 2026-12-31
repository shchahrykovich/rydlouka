import agtermCore
import AppKit

/// FolderOpener opens a folder in another app of this Mac: the folder row's open button, its menu item and `folder.open`.
@MainActor
enum FolderOpener {
    static let finderID = "com.apple.finder"

    /// The app chosen in Settings ▸ Interface, mirrored from `AppSettings.folderOpenerApp` by `SettingsModel`; nil is Finder.
    static var chosenID: String?

    struct App: Equatable {
        let url: URL
        var name: String {
            let name = FileManager.default.displayName(atPath: url.path)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        var bundleID: String? { Bundle(url: url)?.bundleIdentifier }
    }

    static func app(bundleID: String) -> App? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map(App.init(url:))
    }

    /// The chosen app, nil while it is Finder or not installed.
    static var chosenApp: App? { chosenID.flatMap { $0 == finderID ? nil : app(bundleID: $0) } }

    /// The chosen app's name, or its bundle id while it is not installed, so the button never names an app it will not open.
    static var chosenName: String {
        let id = chosenID ?? finderID
        return app(bundleID: id)?.name ?? id
    }

    /// The app `--app` names: the path of an `.app`, then a bundle id, then a name as Finder shows it in the usual folders.
    static func resolve(_ spec: String) -> App? {
        if spec.contains("/") {
            let url = URL(fileURLWithPath: (spec as NSString).expandingTildeInPath)
            return url.pathExtension == "app" && FileManager.default.fileExists(atPath: url.path) ? App(url: url) : nil
        }
        if let app = app(bundleID: spec) { return app }
        let file = spec.hasSuffix(".app") ? spec : spec + ".app"
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/Applications", "/Applications/Utilities", home + "/Applications", "/System/Applications",
                "/System/Applications/Utilities", "/System/Library/CoreServices"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent(file) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
            .map(App.init(url:))
    }

    /// Opens `path` in the app `spec` names, else in the chosen one; returns the app it opened.
    @discardableResult
    static func open(_ path: String, app spec: String? = nil, with launch: (URL, App) async throws -> Void = launch) async throws -> App {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ChatStoreError(message: "\(path) is not a folder on this Mac")
        }
        let app: App
        if let spec {
            guard let named = resolve(spec) else { throw ChatStoreError(message: "no app named \(spec) on this Mac") }
            app = named
        } else {
            let id = chosenID ?? finderID
            guard let chosen = self.app(bundleID: id) else {
                throw ChatStoreError(message: "\(id) is not installed; choose another app in Settings ▸ Interface")
            }
            app = chosen
        }
        // Finder runs a package it is asked to open, an app included
        if app.bundleID == finderID, NSWorkspace.shared.isFilePackage(atPath: URL(fileURLWithPath: path).resolvingSymlinksInPath().path) {
            throw ChatStoreError(message: "\((path as NSString).lastPathComponent) is a package, and Finder would run it. Use Reveal in Finder to see where it is.")
        }
        try await launch(URL(fileURLWithPath: path, isDirectory: true), app)
        return app
    }

    static func openOnGitHub(_ path: String) async throws -> URL {
        guard let page = await Task.detached(operation: { GitHubRepository.page(of: path) }).value else {
            throw ChatStoreError(message: "\((path as NSString).lastPathComponent) is not in a repository on GitHub")
        }
        guard HtmlOverlayRegistry.shared.browser.open(page) else { throw ChatStoreError(message: "no web browser on this Mac") }
        return page
    }

    private static func launch(_ folder: URL, in app: App) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.open([folder], withApplicationAt: app.url, configuration: NSWorkspace.OpenConfiguration()) { @Sendable _, error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }
}
