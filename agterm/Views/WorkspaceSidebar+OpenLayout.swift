import agtermCore
import AppKit

/// The ordinary sidebar under `SidebarLayout.open`: an Open header over every session, then a Projects header over the
/// workspaces, which hold only their channels and folders. Text brightness there says a row's state, not its depth.
extension WorkspaceSidebar.Coordinator {
    enum Section: CaseIterable {
        case open, projects

        var title: String {
            switch self {
            case .open: "Open"
            case .projects: "Projects"
            }
        }

        var id: UUID {
            switch self {
            case .open: Self.openID
            case .projects: Self.projectsID
            }
        }

        private static let openID = UUID()
        private static let projectsID = UUID()
    }

    /// The flagged view has layouts of its own.
    var listsOpenSessions: Bool { store.sidebarMode == .tree && GhosttyApp.shared.sidebarLayout == .open }

    // MARK: - Rows

    func openLayoutRoots() -> [SidebarNode] {
        func section(_ section: Section, _ rows: [SidebarNode]) -> [SidebarNode] {
            rows.isEmpty ? [] : [node(for: section.id, kind: .section)] + rows
        }
        let projection = workspaceProjection
        let projects = projection.filter { !$0.workspace.isRoot }.map { workspace, _ in
            let row = node(for: workspace.id, kind: .workspace)
            row.children = childNodes(of: workspace, sessions: [])
            return row
        }
        return section(.open, projection.flatMap { sessionNodes(for: $0.sessions) }) + section(.projects, projects)
    }

    /// The folder a workspace row stands for, so the folder has no row of its own.
    func mergedFolder(of workspace: Workspace) -> WorkspaceFolder? {
        guard listsOpenSessions, channelRows(of: workspace).isEmpty else { return nil }
        return workspace.folderOfTheSameName
    }

    func mergedFolder(ofRow node: SidebarNode) -> WorkspaceFolder? {
        guard node.kind == .workspace else { return nil }
        return store.workspaces.first { $0.id == node.id }.flatMap(mergedFolder)
    }

    // MARK: - Content

    /// Whether a session has the two lines of the Open list; a companion stays one line under its parent.
    func isOpenRow(_ session: Session) -> Bool { listsOpenSessions && session.parentID == nil }

    func openRowPlace(of session: Session) -> String? {
        guard isOpenRow(session), let workspace = store.workspace(forSession: session.id) else { return nil }
        return OpenSessionRow.place(of: session, in: workspace)
    }

    /// The image of a session's row: its own, else its project's.
    func shownIcon(of session: Session) -> String? { customIcon(session) ?? projectIcon(of: session) }

    private func projectIcon(of session: Session) -> String? {
        guard isOpenRow(session) else { return nil }
        return store.workspace(forSession: session.id).flatMap(customIcon)
    }

    /// What the line under the name adds to its place: what a project's image hides of the built-in icon, and the status.
    func openRowNotes(of session: Session) -> SidebarInfoCellView.Notes? {
        guard isOpenRow(session) else { return nil }
        var symbols: [String] = []
        if customIcon(session) == nil, projectIcon(of: session) != nil {
            if session.flagged { symbols.append("flag.fill") }
            if session.remoteHost != nil { symbols.append(presentationNotice(for: session) == nil ? "cloud" : "icloud.slash") }
            if session.hasSplit { symbols.append(session.splitAxis == .leftRight ? "rectangle.split.2x1" : "rectangle.split.1x2") }
        }
        let indicator = session.agentIndicator
        let state: String? = switch indicator.status {
        case .blocked: "waits for you"
        case .completed: "finished"
        case .active, .idle: nil
        }
        return .init(symbols: symbols, state: state, color: GhosttyApp.shared.statusColor(for: indicator.status, override: indicator.color))
    }

    /// The badge of a workspace row. The Open list shows its sessions' own badges, so only the channels of a folded row count.
    func workspaceUnseen(_ workspace: Workspace) -> Int {
        guard listsOpenSessions else { return effectiveUnseen(displayedUnseen(for: workspace)) }
        guard !expandedWorkspaceIDs.contains(workspace.id) else { return 0 }
        return placeContents(of: workspace).reduce(0) { $0 + $1.1.unseen }
    }

    // MARK: - Cells

    func sectionCell(for node: SidebarNode, in outline: NSOutlineView) -> NSView {
        let identifier = NSUserInterfaceItemIdentifier("section-cell")
        let cell = outline.makeView(withIdentifier: identifier, owner: self) as? SidebarSectionCellView ?? SidebarSectionCellView(identifier)
        cell.apply(Section.allCases.first { $0.id == node.id }?.title ?? "", base: GhosttyApp.shared.sidebarFontSize)
        return cell
    }

    /// Sets how bright a row's name and image are; everything is at full strength outside the Open layout.
    func applyEmphasis(to cell: SidebarCellView, for node: SidebarNode, unseen: Int) {
        guard listsOpenSessions else { return cell.setEmphasis(text: 1, image: 1) }
        guard node.kind == .session else { return cell.setEmphasis(text: unseen > 0 ? 1 : 0.6, image: unseen > 0 ? 1 : 0.55) }
        let waits = unseen > 0 || effectiveIndicator(forSession: node.id).status == .blocked
        cell.setEmphasis(text: waits ? 1 : 0.88, image: 1)
    }

    /// Puts what a fold hides or shows on the row itself, without a reload in the middle of the fold.
    func refreshFoldBadge(of node: SidebarNode) {
        guard listsOpenSessions, let outline = outlineView, let workspace = store.workspaces.first(where: { $0.id == node.id }),
              case let row = outline.row(forItem: node), row >= 0,
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView else { return }
        let unseen = workspaceUnseen(workspace)
        applyBadge(toCell: cell, count: unseen)
        applyEmphasis(to: cell, for: node, unseen: unseen)
        cell.setColors(selected: outline.selectedRowIndexes.contains(row))
    }

    // MARK: - Drops

    /// The container and slot of a gap in the Open list. Sessions are in the order of their projects and folders, so a
    /// gap takes `ids` only among the sessions of the project and folder they are in already.
    func openListGap(_ index: Int, moving ids: [UUID]) -> (UUID, SidebarNode.Kind, Int)? {
        guard let outline = outlineView, let first = ids.first, let workspace = store.workspace(forSession: first) else { return nil }
        func home(_ id: UUID) -> [UUID?] { [store.workspace(forSession: id)?.id, store.folder(ofSession: id)?.id] }
        let wanted = home(first)
        guard ids.allSatisfy({ home($0) == wanted }) else { return nil }
        let rows = (0 ..< outline.numberOfChildren(ofItem: nil)).filter { position in
            guard let node = outline.child(position, ofItem: nil) as? SidebarNode, node.kind == .session else { return false }
            return home(node.id) == wanted
        }
        guard let top = rows.first, let bottom = rows.last, (top ... bottom + 1).contains(index) else { return nil }
        if let folder = store.folder(ofSession: first) { return (folder.id, .folder, index - top) }
        return (workspace.id, .workspace, placeRows(inWorkspace: workspace.id) + index - top)
    }
}

/// The header over a block of rows: small text, no image, no selection.
final class SidebarSectionCellView: SidebarCellView {
    init(_ identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityIdentifier("sidebar-section")
        addSubview(field)
        textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.iconInset),
            field.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            field.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        setEmphasis(text: 0.6, image: 1)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ title: String, base: Double) {
        textField?.stringValue = title
        textField?.font = .systemFont(ofSize: max(10, base - 2), weight: .semibold)
        setColors(selected: false)
    }
}
