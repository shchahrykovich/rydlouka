import AppKit
import agtermCore

/// What the bar's menu does with the shown file or the folder.
extension FilesPage {
    func navigate(_ navigation: HtmlNavigation) -> String? {
        guard [.finder, .open, .app].contains(navigation) else {
            return shown?.navigate(navigation) ?? (shown == nil ? OverlayHtmlError.notRealized : nil)
        }
        return handOff(navigation, path: named)
    }

    /// handOff takes the file or folder at `path` out of the app, the page's own folder with nil.
    func handOff(_ navigation: HtmlNavigation, path: String?) -> String? {
        guard !isRemote else { return OverlayHtmlError.remoteFile }
        if path == nil, navigation == .open { return OverlayHtmlError.openRequiresFile }
        guard navigation == .finder || opensElsewhere(path) else { return OverlayHtmlError.linkElsewhere }
        return HtmlOverlayRegistry.shared.sharing.handOff(navigation, file: file(path))
    }

    func opensElsewhere(_ path: String?) -> Bool { path.map { FileTreeReader.opensElsewhere($0, in: root) } ?? true }

    /// isRemote is a folder on another machine, which has nothing here to open or reveal.
    var isRemote: Bool { replica != nil || overlay.replicaOf != nil }

    /// named is the file the bar names, nil while it names the folder.
    var named: String? { model.sizes.isShown ? nil : model.shownPath }

    func file(_ path: String?) -> URL { URL(fileURLWithPath: path.map { root + "/" + $0 } ?? root) }

    func copyLink() {
        HtmlOverlayRegistry.shared.sharing.copy(URL(fileURLWithPath: overlay.current?.page ?? root).absoluteString)
    }
}
