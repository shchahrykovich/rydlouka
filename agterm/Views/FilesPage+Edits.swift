import AppKit
import agtermCore

/// FilesClipboard is what a Files page put on the pasteboard, good until anything else is copied.
@MainActor
enum FilesClipboard {
    struct Held {
        let change: Int
        let files: [String]
        let isCut: Bool
        /// page is the one that shows another machine's folder, whose files nothing else can take.
        let page: UUID?
    }

    static var board = NSPasteboard.general
    private static var last: Held?
    static var held: Held? { last?.change == board.changeCount ? last : nil }

    static func hold(_ file: String, isCut: Bool, page: UUID?) {
        board.clearContents()
        if page == nil { board.writeObjects([URL(fileURLWithPath: file) as NSURL]) } else { board.setString(file, forType: .string) }
        last = Held(change: board.changeCount, files: [file], isCut: isCut, page: page)
    }

    static var hasFiles: Bool { board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) }
    static var files: [String] {
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
    }

    /// moved forgets the files that were cut, which are not there any more.
    static func moved() {
        board.clearContents()
        last = nil
    }
}

extension FilesPage {
    /// takesEdits is false in a review, which shows copies of files, canEdit also while the tree is not what the user looks at.
    var takesEdits: Bool { overlay.source.reviewID == nil }
    var canEdit: Bool { isOpened && takesEdits && !model.sizes.isShown && !model.history.isShown }

    /// editable is the selected row when it is on disk.
    var editable: FileTree.Row? { canEdit ? model.tree.selectedRow.flatMap { $0.mark == .deleted ? nil : $0 } : nil }

    var canPaste: Bool { canEdit && (isRemote && FilesClipboard.held?.page == id || FilesClipboard.hasFiles) }

    /// folder is where something new goes at `row`: into a folder, beside a file.
    func folder(at row: FileTree.Row?) -> String {
        row.map { $0.kind == .folder ? $0.path : FileTree.parent(of: $0.path) } ?? model.tree.base
    }

    func hold(_ path: String, isCut: Bool) { FilesClipboard.hold(file(path).path, isCut: isCut, page: isRemote ? id : nil) }

    func paste(into folder: String) {
        // a menu built before the last copy cannot show that there is nothing to paste
        guard canPaste else { return model.refusal = "No file was copied" }
        let held = FilesClipboard.held
        if isRemote {
            guard let held, held.page == id else { return model.refusal = "Files from this Mac cannot be pasted into a folder on another machine" }
            return edit(.paste(held.files, into: folder, moves: held.isCut))
        }
        edit(.paste(FilesClipboard.files, into: folder, moves: held?.isCut == true))
    }

    func duplicate(_ path: String) { edit(.paste([file(path).path], into: FileTree.parent(of: path), moves: false)) }

    func make(isFolder: Bool, in folder: String) {
        askName(isFolder ? "New Folder" : "New File", folder.isEmpty ? "" : "In \(FileTree.shown(folder))", button: "Create", name: "") { [weak self] name in
            let path = folder.isEmpty ? name : folder + "/" + name
            guard let self else { return }
            guard !name.contains("/") else { return model.refusal = "“\(name)” cannot be a file name" }
            edit(isFolder ? .newFolder(path) : .newFile(path))
        }
    }

    func rename(_ row: FileTree.Row) {
        let name = (row.path as NSString).lastPathComponent
        askName("Rename “\(row.name)”", "", button: "Rename", name: name, keepsType: row.kind == .file) { [weak self] in self?.edit(.rename(row.path, name: $0)) }
    }

    func trash(_ row: FileTree.Row) {
        let alert = NSAlert()
        alert.messageText = "Move “\(row.name)” to the Trash?"
        if isRemote { alert.informativeText = "It goes to the Trash of the machine this folder is on." }
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        ask(alert) { [weak self] in self?.edit(.trash(row.path)) }
    }

    private func askName(_ title: String, _ detail: String, button: String, name: String, keepsType: Bool = false, _ done: @escaping (String) -> Void) {
        let alert = NSAlert(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        field.stringValue = name
        field.setAccessibilityLabel("Name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        ask(alert) {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { done(name) }
        }
        let stem = keepsType ? (name as NSString).deletingPathExtension : name
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
    }

    private func ask(_ alert: NSAlert, _ done: @escaping () -> Void) {
        guard let window = filesView.window, window.attachedSheet == nil else { return NSSound.beep() }
        alert.beginSheetModal(for: window) { [weak self] in
            self?.focusTree()
            if $0 == .alertFirstButtonReturn { done() }
        }
    }

    func edit(_ edit: FolderEdit) {
        guard canEdit else { return }
        let pick = picks, root = root
        model.refusal = nil
        Task { [weak self, ask] in
            let answer = await ask(.edit(root: root, edit))
            guard let self, !closed, root == self.root else { return }
            guard case .edited(let path) = answer else {
                let reason = if case .failed(let reason) = answer { reason } else { OverlayHtmlError.folderUnread }
                return model.refusal = reason == PageServeFrame.notFolderPage ? "Update Rydlouka on the machine with this folder to change its files" : reason
            }
            if case .paste(_, _, moves: true) = edit { FilesClipboard.moved() }
            if case .rename(let old, _) = edit, let path { model.tree.renamed(old, to: path) }
            // the user went on to something else
            guard let path, pick == picks else { return list() }
            let refusal = await go(to: path, byUser: true)
            if refusal != OverlayHtmlError.folderMoved { model.refusal = refusal }
        }
    }

    /// editKey takes the tree's keys for a change to the selected row.
    func editKey(_ event: NSEvent) -> Bool {
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !event.isARepeat, let row = editable else { return false }
        switch event.keyCode {
        case 51 where held == .command: trash(row)
        case 120 where held.isEmpty: rename(row)
        default: return false
        }
        return true
    }
}

// the Edit menu reaches the tree here; its filter and the file beside it have their own Copy and Paste
extension FilesView: NSMenuItemValidation {
    @objc func copy(_: Any?) { hold(isCut: false) }
    @objc func cut(_: Any?) { hold(isCut: true) }

    @objc func paste(_: Any?) {
        guard pageHidden?() != true, let page = model.page else { return }
        page.paste(into: page.folder(at: model.tree.selectedRow))
    }

    private func hold(isCut: Bool) {
        guard pageHidden?() != true, let page = model.page, let row = page.editable else { return }
        page.hold(row.path, isCut: isCut)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard pageHidden?() != true, let page = model.page else { return false }
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): return page.editable != nil
        case #selector(paste(_:)): return page.canPaste
        default: return true
        }
    }
}
