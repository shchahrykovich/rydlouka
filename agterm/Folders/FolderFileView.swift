import agtermCore
import AVKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// A file as the folder view shows it, made off the main actor.
enum FolderDocument: Equatable, Sendable {
    /// A page made here; `script` fills it in, and the file's own code never runs.
    case page(html: String, script: Script)
    /// An HTML file with the styles and pictures beside it.
    case file
    case pdf(Data)
    /// A video or a sound that macOS can play.
    case media
    /// Any other file that is not text: what Quick Look shows for it.
    case preview
    /// A pipe whose program has not written yet.
    case waiting
    case failure(String)

    enum Script: Sendable { case none, markdown, text }

    static func load(_ path: String) async -> FolderDocument {
        let assets = MarkdownAssets.shared
        guard PipeFile.isPipe(path) else {
            let document = await Task.detached(priority: .userInitiated) { read(path, assets: assets) }.value
            guard document == .preview, FolderListing.isMedia(path) else { return document }
            let isPlayable = try? await AVURLAsset(url: URL(fileURLWithPath: path)).load(.isPlayable)
            return isPlayable == true ? .media : .preview
        }
        switch await PipeFile.load(path: path, maxBytes: TextPage.maxBytes) {
        case .failure(let failure): return .failure(failure.description)
        case .success(let data): return await Task.detached(priority: .userInitiated) { piped(data, from: path, assets: assets) }.value
        }
    }

    private static func piped(_ data: Data, from path: String, assets: MarkdownAssets) -> FolderDocument {
        FolderListing.kind(ofFile: path) == .markdown ? MarkdownProbe.probe(data, path: path).page { markdown($0, assets) }
            : TextProbe.text(data, path: path).page { text($0, of: path, assets) }
    }

    private static func markdown(_ file: MarkdownProbe, _ assets: MarkdownAssets) -> FolderDocument {
        .page(html: MarkdownPage.html(markdown: file.markdown, images: file.images, style: assets.style, links: true), script: .markdown)
    }

    private static func text(_ text: String, of path: String, _ assets: MarkdownAssets) -> FolderDocument {
        .page(html: TextPage.html(text: text, language: TextPage.language(forFile: path), line: nil, style: assets.textStyle, wrap: true, bare: true), script: .text)
    }

    private static func read(_ path: String, assets: MarkdownAssets) -> FolderDocument {
        switch FolderListing.kind(ofFile: path) {
        case .markdown:
            return MarkdownProbe.load(path: path).page { markdown($0, assets) }
        case .page:
            return DocumentProbe.load(path: path).page { _ in .file }
        case .picture:
            return ImageProbe.load(path: path).page { image in
                .page(html: ImagePage.html(data: image.1, mimeType: image.0.mimeType), script: .none)
            }.orPreview(of: path)
        case .drawing:
            return TextProbe.load(path: path).page { .page(html: ImagePage.html(data: Data($0.utf8), mimeType: "image/svg+xml"), script: .none) }
        case .pdf:
            return PdfPage.read(path: path).page { .pdf($0) }.orPreview(of: path)
        case .text:
            return TextProbe.load(path: path).page { text($0, of: path, assets) }.orPreview(of: path)
        }
    }

    // a file nobody can read has nothing to preview, so its message stays
    private func orPreview(of path: String) -> FolderDocument {
        guard case .failure = self, FileManager.default.isReadableFile(atPath: path), !Self.canReachTheNetwork(path) else { return self }
        return .preview
    }

    private static let networkTypes: [UTType] = [.html, .xml, .webArchive, .internetLocation, .emailMessage, .epub]
    private static let networkExtensions: Set<String> = ["mhtml", "mht", "xhtml", "xht", "shtml"]

    /// Whether Quick Look could load something from the network for the file. `DocumentRules` holds only for a page made here.
    private static func canReachTheNetwork(_ path: String) -> Bool {
        let file = URL(fileURLWithPath: path)
        return [file, file.resolvingSymlinksInPath()].contains { url in
            let name = url.pathExtension.lowercased()
            let types = [UTType(filenameExtension: name), try? url.resourceValues(forKeys: [.contentTypeKey]).contentType].compactMap { $0 }
            return networkExtensions.contains(name) || types.contains { type in networkTypes.contains { type.conforms(to: $0) } }
        }
    }
}

private extension Result where Failure: CustomStringConvertible {
    func page(_ make: (Success) -> FolderDocument) -> FolderDocument {
        switch self {
        case .success(let value): make(value)
        case .failure(let failure): .failure(failure.description)
        }
    }
}

struct FolderFileView: View {
    let file: String
    let root: String
    let revision: Int
    let theme: HtmlOverlayTheme
    let onShow: (String) -> Void
    let onClose: () -> Void
    /// Takes the way to ask how far down the page is.
    var onPlace: (@escaping () async -> Double) -> Void = { _ in }
    @State private var shown: Shown?

    struct Shown: Equatable {
        let file: String
        let revision: Int
        let document: FolderDocument
    }

    private struct Version: Hashable {
        let file: String
        let revision: Int
    }

    var body: some View {
        ZStack {
            if let shown {
                switch shown.document {
                case .waiting:
                    note("Waiting for the program behind this pipe. It may ask you first.\n\(shown.file)")
                case .failure(let message):
                    note(message)
                case .media, .preview:
                    FolderPreview(shown: shown, onClose: onClose)
                case .page, .file, .pdf:
                    FolderWebView(shown: shown, root: root, theme: theme, onShow: onShow, onClose: onClose, onPlace: onPlace)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Version(file: file, revision: revision)) {
            if PipeFile.isPipe(file) { shown = Shown(file: file, revision: revision, document: .waiting) }
            let document = await FolderDocument.load(file)
            guard !Task.isCancelled else { return }
            shown = Shown(file: file, revision: revision, document: document)
        }
        .accessibilityIdentifier("folder-file")
    }

    private func note(_ text: String) -> some View {
        Text(text).opacity(0.6).multilineTextAlignment(.center).textSelection(.enabled).padding(24)
    }
}

struct FolderWebView: NSViewRepresentable {
    let shown: FolderFileView.Shown
    let root: String
    let theme: HtmlOverlayTheme
    let onShow: (String) -> Void
    let onClose: () -> Void
    var onPlace: (@escaping () async -> Double) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> HtmlOverlayWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = HtmlOverlayWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        view.setAccessibilityIdentifier("folder-file-page")
        onPlace { [weak view] in
            let page = "scrollY / Math.max(1, document.documentElement.scrollHeight - innerHeight)"
            return (try? await view?.evaluateJavaScript(page, in: nil, contentWorld: Coordinator.world) as? Double) ?? 0
        }
        return view
    }

    func updateNSView(_ view: HtmlOverlayWebView, context: Context) {
        view.onCancel = onClose
        context.coordinator.onShow = onShow
        context.coordinator.root = root
        context.coordinator.show(shown, theme: theme, in: view)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var onShow: (String) -> Void = { _ in }
        var root = ""
        private var shown: FolderFileView.Shown?
        private var theme: HtmlOverlayTheme?
        private var scroll: (x: Double, y: Double)?
        fileprivate static let world = WKContentWorld.world(name: "agterm-folder")

        func show(_ next: FolderFileView.Shown, theme: HtmlOverlayTheme, in view: WKWebView) {
            guard next != shown || theme != self.theme else { return }
            let isSameFile = next.file == shown?.file
            (shown, self.theme) = (next, theme)
            guard isSameFile else {
                scroll = nil
                if view.magnification != 1 { view.magnification = 1 }
                return load(next, theme: theme, in: view)
            }
            // a file that changed on disk stays where the user was reading
            view.evaluateJavaScript("[scrollX, scrollY]", in: nil, in: Self.world) { [weak self, weak view] result in
                guard let self, let view, shown == next else { return }
                if case .success(let value) = result, let place = value as? [Double], place.count == 2 { scroll = (place[0], place[1]) }
                load(next, theme: theme, in: view)
            }
        }

        private func load(_ shown: FolderFileView.Shown, theme: HtmlOverlayTheme, in view: WKWebView) {
            Task { [weak self, weak view] in
                guard let view else { return }
                let isFiltered = await DocumentRules.shared.install(on: view.configuration.userContentController)
                guard let self, shown == self.shown, theme == self.theme else { return }
                guard isFiltered else { return _ = view.loadHTMLString(DocumentRules.unavailable, baseURL: nil) }
                fill(view, with: shown, theme: theme)
            }
        }

        private func fill(_ view: WKWebView, with shown: FolderFileView.Shown, theme: HtmlOverlayTheme) {
            let controller = view.configuration.userContentController
            controller.removeAllUserScripts()
            func add(_ source: String, _ time: WKUserScriptInjectionTime) {
                controller.addUserScript(WKUserScript(source: source, injectionTime: time, forMainFrameOnly: true, in: Self.world))
            }
            let file = URL(fileURLWithPath: shown.file)
            let reading = if case .page(_, let script) = shown.document { script != .none } else { false }
            // a page with no script is a picture or a drawing
            let picture = if case .page(_, .none) = shown.document { true } else { false }
            (view as? HtmlOverlayWebView)?.showsPicture = picture
            let page = reading ? theme.reading : theme
            view.appearance = NSAppearance(named: page.dark ? .darkAqua : .aqua)
            view.underPageBackgroundColor = NSColor(agtermHex: page.background)
            switch shown.document {
            case .waiting, .failure, .media, .preview:
                break
            case .page(let html, let script):
                add(theme.script(themed: true, reading: reading), .atDocumentStart)
                if script == .markdown { add(MarkdownAssets.shared.script, .atDocumentEnd) }
                if script == .text { add(MarkdownAssets.shared.textScript, .atDocumentEnd) }
                view.loadHTMLString(html, baseURL: file)
            case .file:
                add(theme.script(themed: true), .atDocumentStart)
                view.loadFileURL(file, allowingReadAccessTo: URL(fileURLWithPath: root, isDirectory: true))
            case .pdf(let data):
                view.load(data, mimeType: PdfPage.mimeType, characterEncodingName: "", baseURL: file)
            }
        }

        func webView(_ view: WKWebView, didFinish _: WKNavigation!) {
            guard let scroll else { return }
            self.scroll = nil
            view.evaluateJavaScript("scrollTo(\(scroll.x), \(scroll.y))", in: nil, in: Self.world, completionHandler: nil)
        }

        // a link to a file of the folder opens it in the tree, and any other one leaves for the browser
        func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .linkActivated, let url = action.request.url else {
                return action.targetFrame == nil ? .cancel : .allow
            }
            guard url.isFileURL else {
                if let scheme = url.scheme?.lowercased(), LinkPolicy.permittedSchemes.contains(scheme) { NSWorkspace.shared.open(url) }
                return .cancel
            }
            if url.fragment != nil, url.path == shown?.file { return .allow }
            if let path = FolderListing.path(of: url.path, in: root) { onShow(path) }
            return .cancel
        }
    }
}

/// A player for a video or a sound, and Quick Look for a document of another app.
private struct FolderPreview: NSViewRepresentable {
    let shown: FolderFileView.Shown
    let onClose: () -> Void

    func makeNSView(context _: Context) -> FolderPreviewView { FolderPreviewView() }

    func updateNSView(_ view: FolderPreviewView, context _: Context) {
        view.onClose = onClose
        view.show(shown.document, of: shown.file, revision: shown.revision)
    }

    static func dismantleNSView(_ view: FolderPreviewView, coordinator _: ()) { view.clear() }
}

final class FolderPreviewView: NSView {
    var onClose: () -> Void = {}
    private(set) var player: AVPlayerView?
    private(set) var quickLook: QLPreviewView?
    private var shown: (document: FolderDocument, file: String, revision: Int)?

    func show(_ document: FolderDocument, of file: String, revision: Int) {
        if let shown, shown == (document, file, revision) { return }
        clear()
        shown = (document, file, revision)
        let url = URL(fileURLWithPath: file)
        if document == .media {
            let view = AVPlayerView(frame: bounds)
            view.controlsStyle = .inline
            view.player = AVPlayer(url: url)
            player = view
            fill(with: view)
        } else if let view = QLPreviewView(frame: bounds, style: .normal) {
            quickLook = view
            fill(with: view)
            view.previewItem = url as NSURL
        }
    }

    /// Stops the sound too, which goes on without the view.
    func clear() {
        player?.player?.pause()
        player?.player = nil
        player?.removeFromSuperview()
        // never close(): it aborts the app when Quick Look has not activated the view yet
        quickLook?.previewItem = nil
        quickLook?.removeFromSuperview()
        (player, quickLook, shown) = (nil, nil, nil)
    }

    private func fill(with view: NSView) {
        view.autoresizingMask = [.width, .height]
        view.setAccessibilityIdentifier("folder-file-preview")
        addSubview(view)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose() } else { super.keyDown(with: event) }
    }
}
