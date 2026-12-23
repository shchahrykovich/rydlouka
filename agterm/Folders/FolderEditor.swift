import agtermCore
import AppKit
import Observation
import SwiftUI

/// The text of the file being edited, and what the disk had when it was read.
@MainActor
@Observable
final class FolderEditor {
    let path: String
    /// How far down the reader was, from 0 to 1.
    let place: Double
    @ObservationIgnored private(set) var text: String
    private(set) var isDirty = false
    /// The file on disk is no longer the one that was read.
    private(set) var hasConflict = false
    private(set) var error: String?
    private(set) var showsPatch = false
    /// Grows when the text comes from the disk and not from the keyboard.
    private(set) var loads = 0
    @ObservationIgnored private var base: String?

    init?(path: String, place: Double = 0) {
        guard let text = FileSave.read(path) else { return nil }
        self.path = path
        self.place = place
        self.text = text
        base = text
    }

    func type(_ text: String) {
        self.text = text
        if !isDirty { isDirty = true }
    }

    /// Whether nothing is left to save. While the disk has another text only the user can say which one stays.
    @discardableResult
    func save() -> Bool {
        guard isDirty else { return true }
        guard !hasConflict else { return false }
        do {
            try FileSave.write(text, to: path, expecting: base)
            (base, isDirty, error) = (text, false, nil)
            return true
        } catch FileSave.Failure.changed {
            hasConflict = true
        } catch FileSave.Failure.failed(let reason) {
            error = reason
        } catch {
            self.error = error.localizedDescription
        }
        return false
    }

    /// Compares with the disk after the file changed there. Text that was not edited follows the disk.
    func check() {
        let disk = FileSave.read(path)
        if let disk, let base, disk.utf8.elementsEqual(base.utf8) {
            if hasConflict { (hasConflict, showsPatch) = (false, false) }
        } else if isDirty || disk == nil {
            if !hasConflict { hasConflict = true }
        } else {
            load(disk)
        }
    }

    func keepMine() {
        base = FileSave.read(path)
        (hasConflict, showsPatch, isDirty) = (false, false, true)
    }

    func loadFromDisk() { load(FileSave.read(path)) }

    func togglePatch() { showsPatch.toggle() }

    private func load(_ disk: String?) {
        guard let disk else { return NSSound.beep() }
        (text, base) = (disk, disk)
        (isDirty, hasConflict, showsPatch, error) = (false, false, false, nil)
        loads += 1
    }
}

struct FolderEditorView: View {
    let editor: FolderEditor
    let theme: HtmlOverlayTheme
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if editor.hasConflict {
                bar("This file changed on disk while you were editing it.") {
                    Button(editor.showsPatch ? "Show My Text" : "Show Changes") { editor.togglePatch() }
                    Button("Load from Disk") { editor.loadFromDisk() }
                    Button("Keep My Text") { editor.keepMine() }
                }
            } else if let error = editor.error {
                bar("The file was not saved. \(error)") { Button("Try Again") { editor.save() } }
            }
            ZStack {
                FolderTextEditor(editor: editor, theme: theme.reading, drawsBackground: theme.reading.background != theme.background, onClose: onClose)
                    .opacity(editor.showsPatch ? 0 : 1)
                if editor.showsPatch {
                    FolderPatchView(name: editor.path, version: editor.loads, theme: theme, onClose: onClose) { [path = editor.path, text = editor.text] in
                        FolderGit.patch(from: path, to: text)
                    }
                }
            }
        }
        .accessibilityIdentifier("folder-editor")
    }

    private func bar(_ text: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(nsColor: MarkColor.waiting)).accessibilityHidden(true)
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                buttons()
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            PageLine()
        }
    }
}

private struct FolderTextEditor: NSViewRepresentable {
    let editor: FolderEditor
    let theme: HtmlOverlayTheme
    let drawsBackground: Bool
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(editor: editor) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let view = FolderTextView(frame: .zero)
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        view.drawsBackground = false
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 24, height: 12)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        let paragraph = NSMutableParagraphStyle()
        (paragraph.minimumLineHeight, paragraph.maximumLineHeight) = (20, 20)
        view.defaultParagraphStyle = paragraph
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.typingAttributes[.paragraphStyle] = paragraph
        view.setAccessibilityIdentifier("folder-editor-text")
        view.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? FolderTextView else { return }
        view.onClose = onClose
        let text = NSColor(agtermHex: theme.foreground) ?? .textColor
        let background = NSColor(agtermHex: theme.background) ?? .textBackgroundColor
        view.appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
        (view.textColor, view.insertionPointColor, scroll.backgroundColor) = (text, text, background)
        // as the page it replaces, which shows the view's own color unless Settings give reading pages one
        scroll.drawsBackground = drawsBackground
        guard context.coordinator.loads != editor.loads else { return }
        let isFirst = context.coordinator.loads == nil
        context.coordinator.loads = editor.loads
        view.string = editor.text
        view.undoManager?.removeAllActions(withTarget: view.textStorage as Any)
        guard isFirst else { return }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        Task { [place = editor.place] in
            view.window?.makeFirstResponder(view)
            view.showPlace(place)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let editor: FolderEditor
        var loads: Int?

        init(editor: FolderEditor) { self.editor = editor }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            editor.type(view.string)
        }
    }
}

final class FolderTextView: NSTextView {
    var onClose: () -> Void = {}

    // Esc would offer words to complete
    override func cancelOperation(_: Any?) { onClose() }

    /// Scrolls to where the reader was, and puts the caret there.
    func showPlace(_ place: Double) {
        guard place > 0, let clip = enclosingScrollView?.contentView, let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        layoutSubtreeIfNeeded()
        let top = place * max(0, frame.height - clip.bounds.height)
        scroll(NSPoint(x: 0, y: top))
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: NSPoint(x: 0, y: top + 20)), length: 0))
    }
}

/// The edit controls in the title bar, for the file on screen.
struct FolderEditButtons: View {
    let browser: FolderBrowser
    let isFile: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let editor = browser.editor {
                if editor.isDirty {
                    Text("Not saved").font(.callout).opacity(0.65)
                    Button("Cancel") { browser.dropEditor() }
                } else {
                    Button("Done") { browser.leaveEditor() }
                }
                Button("Save") { editor.save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!editor.isDirty || editor.hasConflict)
            } else {
                Button("Edit") { Task { await browser.edit() } }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!isFile || !browser.isEditable)
                    .help("Edit this file (⌘E)")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .terminalColorScheme()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("folder-edit")
    }
}
