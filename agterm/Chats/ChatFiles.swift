import agtermCore
import AppKit
import QuickLook
import QuickLookThumbnailing
import SwiftUI

/// The files of a message: a picture shown small, any other file as a card. A click opens Quick Look, never the file's app:
/// anything may write a chat, an agent misled by a page it read included.
struct ChatFileList: View {
    let files: [ChatFile]
    let chromeText: Color
    @State private var shown: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(files, id: \.url) { file in
                Button { shown = file.url } label: {
                    if file.isImage { ChatPicture(url: file.url, chromeText: chromeText) } else { card(file) }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Quick Look") { shown = file.url }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([file.url as NSURL])
                    }
                }
                .toolTip(file.name)
                .accessibilityLabel(file.name)
                .accessibilityHint("Opens Quick Look")
                .accessibilityIdentifier("chat-file")
            }
        }
        .quickLookPreview($shown, in: files.map(\.url))
    }

    private func card(_ file: ChatFile) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)).font(.system(size: 11)).opacity(0.6)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(width: 260, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(chromeText.opacity(0.08)))
        .contentShape(Rectangle())
    }
}

/// A picture, made small by Quick Look off the main thread, so a large one does not stop the page.
private struct ChatPicture: View {
    let url: URL
    let chromeText: Color
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(maxWidth: 320, maxHeight: 240, alignment: .leading)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(chromeText.opacity(0.08)).frame(width: 160, height: 120)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 320, height: 240),
                                                       scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }
}

/// The files picked for the next message, each with a button that takes it off.
struct ChatPendingFiles: View {
    let files: [URL]
    let chromeText: Color
    let remove: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(files, id: \.self) { url in
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
                        Text(url.lastPathComponent).font(.system(size: 12)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
                        Button { remove(url) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 16, height: 16).contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .opacity(0.7)
                        .accessibilityLabel("Remove \(url.lastPathComponent)")
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(chromeText.opacity(0.1)))
                    .toolTip(url.path)
                }
            }
            .padding(.horizontal, 6)
        }
        .accessibilityIdentifier("chat-pending-files")
    }
}

enum ChatFiles {
    /// Whether a drop or a paste of `pasteboard` gives files: a file of Finder, or a picture without text.
    static func offered(on pasteboard: NSPasteboard, forPaste: Bool) -> Bool {
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return true }
        // a copy from a page holds its text and a picture of it, and pasting the text is what is meant
        if forPaste, pasteboard.availableType(from: [.string]) != nil { return false }
        return pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    /// The files of `pasteboard`; a picture is saved to a temporary file, which the chat copies when the message is sent.
    static func files(on pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls }
        let png = pasteboard.data(forType: .png)
            ?? pasteboard.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        guard let png else { return [] }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-paste/\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("Pasted image.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: file)
            return [file]
        } catch {
            return []
        }
    }

    @MainActor static func choose(in window: NSWindow?, then add: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Attach"
        guard let window else {
            if panel.runModal() == .OK { add(panel.urls) }
            return
        }
        panel.beginSheetModal(for: window) { if $0 == .OK { add(panel.urls) } }
    }
}

/// Lies over the whole chat page and takes files dropped anywhere on it, the field included, whose editor would type their paths,
/// and ⌘V while the field has the keyboard. It lets every click through.
struct ChatFileCatcher: NSViewRepresentable {
    let onFiles: ([URL]) -> Void
    let onTargeted: (Bool) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.registerForDraggedTypes([.fileURL, .png, .tiff])
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onFiles = onFiles
        view.onTargeted = onTargeted
    }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.stopWatchingKeys() }

    final class CatcherView: NSView {
        var onFiles: ([URL]) -> Void = { _ in }
        var onTargeted: (Bool) -> Void = { _ in }
        private var monitor: Any?

        // a drag finds a view by its dragged types, not by this
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            guard ChatFiles.offered(on: sender.draggingPasteboard, forPaste: false) else { return [] }
            onTargeted(true)
            return .copy
        }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) { onTargeted(false) }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            onTargeted(false)
            let files = ChatFiles.files(on: sender.draggingPasteboard)
            guard !files.isEmpty else { return false }
            onFiles(files)
            return true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatchingKeys()
            guard window != nil else { return }
            // before the menu, which would give ⌘V to the field as text
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, isPaste(event), fieldHasKeyboard(in: event), ChatFiles.offered(on: .general, forPaste: true) else { return event }
                let files = ChatFiles.files(on: .general)
                guard !files.isEmpty else { return event }
                onFiles(files)
                return nil
            }
        }

        func stopWatchingKeys() {
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
        }

        private func isPaste(_ event: NSEvent) -> Bool {
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
                && GhosttySurfaceView.isPasteChord(keyCode: event.keyCode,
                                                   produced: event.characters(byApplyingModifiers: .command) ?? event.charactersIgnoringModifiers,
                                                   layoutIsASCIICapable: KeyboardLayout.isASCIICapable)
        }

        /// The only field of the page is the one to write in, so a field being edited inside it is that one.
        private func fieldHasKeyboard(in event: NSEvent) -> Bool {
            guard let window, event.window === window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
                  let field = editor.delegate as? NSView else { return false }
            let page = convert(bounds, to: nil), place = field.convert(field.bounds, to: nil)
            return page.contains(NSPoint(x: place.midX, y: place.midY))
        }
    }
}
