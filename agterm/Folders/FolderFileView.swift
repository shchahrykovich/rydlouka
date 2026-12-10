import agtermCore
import SwiftUI
import WebKit

/// A file as the folder view shows it, made off the main actor.
enum FolderDocument: Equatable, Sendable {
    /// A page made here; `script` fills it in, and the file's own code never runs.
    case page(html: String, script: Script)
    /// An HTML file with the styles and pictures beside it.
    case file
    case pdf(Data)
    case failure(String)

    enum Script: Sendable { case none, markdown, text }

    static func load(_ path: String) async -> FolderDocument {
        let assets = MarkdownAssets.shared
        return await Task.detached(priority: .userInitiated) { read(path, assets: assets) }.value
    }

    private static func read(_ path: String, assets: MarkdownAssets) -> FolderDocument {
        switch FolderListing.kind(ofFile: path) {
        case .markdown:
            return MarkdownProbe.load(path: path).page { file in
                .page(html: MarkdownPage.html(markdown: file.markdown, images: file.images, style: assets.style, links: true), script: .markdown)
            }
        case .page:
            return DocumentProbe.load(path: path).page { _ in .file }
        case .picture:
            return ImageProbe.load(path: path).page { image in
                .page(html: ImagePage.html(data: image.1, mimeType: image.0.mimeType), script: .none)
            }
        case .drawing:
            return TextProbe.load(path: path).page { .page(html: ImagePage.html(data: Data($0.utf8), mimeType: "image/svg+xml"), script: .none) }
        case .pdf:
            return PdfPage.read(path: path).page { .pdf($0) }
        case .text:
            return TextProbe.load(path: path).page { text in
                .page(html: TextPage.html(text: text, language: TextPage.language(forFile: path), line: nil, style: assets.textStyle, bare: true),
                      script: .text)
            }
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
                if case .failure(let message) = shown.document {
                    Text(message).opacity(0.6).multilineTextAlignment(.center).textSelection(.enabled).padding(24)
                } else {
                    FolderWebView(shown: shown, root: root, theme: theme, onShow: onShow, onClose: onClose)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Version(file: file, revision: revision)) {
            let document = await FolderDocument.load(file)
            guard !Task.isCancelled else { return }
            shown = Shown(file: file, revision: revision, document: document)
        }
        .accessibilityIdentifier("folder-file")
    }
}

private struct FolderWebView: NSViewRepresentable {
    let shown: FolderFileView.Shown
    let root: String
    let theme: HtmlOverlayTheme
    let onShow: (String) -> Void
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> HtmlOverlayWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = HtmlOverlayWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        view.setAccessibilityIdentifier("folder-file-page")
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
        private static let world = WKContentWorld.world(name: "agterm-folder")

        func show(_ next: FolderFileView.Shown, theme: HtmlOverlayTheme, in view: WKWebView) {
            guard next != shown || theme != self.theme else { return }
            let isSameFile = next.file == shown?.file
            (shown, self.theme) = (next, theme)
            guard isSameFile else {
                scroll = nil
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
            view.appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
            view.underPageBackgroundColor = NSColor(agtermHex: theme.background)
            switch shown.document {
            case .failure:
                break
            case .page(let html, let script):
                add(theme.script(themed: true), .atDocumentStart)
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
