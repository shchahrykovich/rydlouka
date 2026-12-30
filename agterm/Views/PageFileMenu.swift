import agtermCore
import SwiftUI

/// PageFileItems are the menu items that hand a file or folder to another app, the same at a page's name and on the rows
/// of a folder page.
struct PageFileItems: View {
    let url: URL
    let isFolder: Bool
    let act: (HtmlNavigation) -> Void

    var body: some View {
        let sharing = HtmlOverlayRegistry.shared.sharing
        if let app = sharing.chosenApp { Button("Open in \(app)") { act(.app) } }
        if !isFolder {
            Button("Open in Default App") { act(.open) }.disabled(sharing.opener(of: url) == nil)
        }
        Button("Show in Finder") { act(.finder) }
    }
}

/// FilesRowItems is absent for a folder on another machine.
struct FilesRowItems: View {
    let model: FilesModel
    let path: String
    let isFolder: Bool
    var isDeleted = false

    var body: some View {
        if let page = model.page, !page.isRemote {
            let url = page.file(path)
            PageFileItems(url: url, isFolder: isFolder) { _ = HtmlOverlayRegistry.shared.sharing.handOff($0, file: url) }
                .disabled(isDeleted)
        }
    }
}

/// PageNameMenu makes the name in a page's strip a menu that takes the page out of the app. A page of a file on another
/// Mac keeps the menu with its items disabled.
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
        .id([filesPage?.named.url.path ?? "", FolderOpener.chosenID ?? ""])
        .accessibilityIdentifier("htmlOverlay.menu")
    }

    @ViewBuilder private var items: some View {
        switch overlay.source {
        case .url:
            Button("Open in Browser") { act(.browser) }
            Button("Copy Link") { HtmlOverlayRegistry.shared.copyLink(overlay.id) }
        case .replica(let path, _):
            PageFileItems(url: URL(fileURLWithPath: path), isFolder: false, act: act).disabled(true)
        case .files:
            if let filesPage {
                let named = filesPage.named
                PageFileItems(url: named.url, isFolder: named.isFolder, act: act).disabled(filesPage.isRemote || named.isDeleted)
            }
        case .file(let path, _), .image(let path), .markdown(let path), .text(let path, _), .document(let path), .pdf(let path):
            PageFileItems(url: URL(fileURLWithPath: overlay.current?.page ?? path), isFolder: false, act: act)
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
