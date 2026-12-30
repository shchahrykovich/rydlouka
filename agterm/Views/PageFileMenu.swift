import agtermCore
import SwiftUI

/// PageFileItems are the menu items that hand a file or folder to another app, the same at a page's name and on the rows
/// of a folder page.
struct PageFileItems: View {
    let url: URL
    let isFolder: Bool
    /// opens is false for a link another app must not be handed.
    var opens = true
    let act: (HtmlNavigation) -> Void

    var body: some View {
        let sharing = HtmlOverlayRegistry.shared.sharing
        if let app = sharing.chosenApp { Button("Open in \(app)") { act(.app) }.disabled(!opens) }
        if !isFolder {
            Button("Open in Default App") { act(.open) }.disabled(!opens || sharing.opener(of: url) == nil)
        }
        Button("Show in Finder") { act(.finder) }
    }
}

/// PathCopyItems copy where a file or folder is, on whichever machine it is on.
struct PathCopyItems: View {
    let path: String
    /// relative is the path inside the folder shown, empty for that folder itself.
    var relative: String?

    var body: some View {
        Button("Copy Path") { copy(path) }
        if let relative { Button("Copy Relative Path") { copy(relative) }.disabled(relative.isEmpty) }
    }

    private func copy(_ text: String) { HtmlOverlayRegistry.shared.sharing.copy(text) }
}

/// FilesRowItems has only the copy items for a folder on another machine.
struct FilesRowItems: View {
    let model: FilesModel
    let path: String
    let isFolder: Bool
    var isDeleted = false

    var body: some View {
        if let page = model.page {
            if !isFolder, page.canShowHistory {
                Button("Show History") { page.showHistory(of: path) }
                Divider()
            }
            if !page.isRemote {
                PageFileItems(url: page.file(path), isFolder: isFolder, opens: page.opensElsewhere(path)) { _ = page.handOff($0, path: path) }
                    .disabled(isDeleted)
                Divider()
            }
            PathCopyItems(path: page.file(path).path, relative: path)
        }
    }
}

/// PageNameMenu makes the name in a page's strip a menu that takes the page out of the app. A page of a file on another
/// Mac keeps the menu with only the copy items enabled.
struct PageNameMenu<Name: View>: View {
    let overlay: HtmlOverlay
    let filesPage: FilesPage?
    let foreground: Color
    @ViewBuilder let name: Name

    var body: some View {
        Menu { items } label: {
            HStack(spacing: 5) {
                name
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(foreground.opacity(0.55))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(HtmlToolbarButtonStyle(tint: foreground, width: nil))
        .menuIndicator(.hidden)
        // a menu shown once keeps its width, which cuts the longer items another file or app brings
        .id([filesPage?.named ?? "", FolderOpener.chosenID ?? ""])
        .accessibilityIdentifier("htmlOverlay.menu")
    }

    @ViewBuilder private var items: some View {
        switch overlay.source {
        case .url:
            Button("Open in Browser") { act(.browser) }
            Button("Copy Link") { HtmlOverlayRegistry.shared.copyLink(overlay.id) }
        case .replica(let path, _):
            PageFileItems(url: URL(fileURLWithPath: path), isFolder: false, act: act).disabled(true)
            Divider()
            PathCopyItems(path: path)
        case .files:
            if let filesPage {
                let path = filesPage.named, isDeleted = path.map(filesPage.isGone) ?? false
                if let path, filesPage.canShowHistory {
                    Button("Show History") { filesPage.showHistory(of: path) }
                    Divider()
                }
                PageFileItems(url: filesPage.file(path), isFolder: path == nil, opens: filesPage.isRemote || filesPage.opensElsewhere(path), act: act)
                    .disabled(filesPage.isRemote || isDeleted)
                Divider()
                PathCopyItems(path: filesPage.file(path).path, relative: path ?? "")
            }
        case .file(let path, _), .image(let path), .markdown(let path), .text(let path, _), .document(let path), .pdf(let path):
            let path = overlay.current?.page ?? path
            PageFileItems(url: URL(fileURLWithPath: path), isFolder: false, opens: FileTreeReader.keepsType(path), act: act)
            Divider()
            PathCopyItems(path: path)
        case .unreadable, .review:
            EmptyView()
        }
    }

    private func act(_ navigation: HtmlNavigation) { _ = HtmlOverlayRegistry.shared.navigate(overlay.id, navigation) }
}

extension PageNameMenu where Name == EmptyView {
    static func shows(_ source: HtmlSource) -> Bool {
        switch source {
        case .unreadable, .review: false
        default: true
        }
    }
}
