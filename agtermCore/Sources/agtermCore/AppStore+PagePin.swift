import Foundation

/// PagePin records how a page came into a split pane through the strip's pin button: the size it floated at
/// (nil for full) and what the pin did to the split, which unpin undoes.
public struct PagePin: Equatable, Sendable {
    public enum Split: Equatable, Sendable {
        /// existing: the split was shown already and stays.
        case existing
        /// shown: the pin showed a hidden split; unpin hides it again.
        case shown
        /// created: the pin made the split; unpin closes it, ending the shell the page covered all along.
        case created
    }

    public let size: OverlayFloatingSize?
    public let split: Split
}

/// PageSplitToggle is what a page strip's pin button does next.
public enum PageSplitToggle: Equatable, Sendable {
    /// pin moves the session-wide page into this pane of a split, the one not focused, so the other stays typable.
    case pin(OverlayPane)
    /// unpin puts a pane's page back over the whole session.
    case unpin
}

extension AppStore {
    /// pageSplitToggle is what the strip's pin button does for page `id`, nil where it cannot act: a page row, a page
    /// another Mac opened or shows, a hidden page, a target pane holding an overlay, a page whose session slot is
    /// taken, or a review, which stays where `ReviewPlace` says it opened.
    public func pageSplitToggle(_ id: UUID) -> PageSplitToggle? {
        guard let slot = htmlOverlaySlot(id), slot.session.content == .terminal,
              htmlOverlay(withID: id)?.source.reviewID == nil else { return nil }
        let session = slot.session
        guard session.remoteOverlays.candidate(job: id.uuidString) == nil else { return nil }
        if let pane = slot.pane {
            guard let overlay = session.paneOverlay(pane), let page = overlay.html, page.replicaOf == nil, !overlay.hidden,
                  !session.overlayActive, session.remoteOverlays.slot(nil) == nil, !pageBelongsRemote(session, pane: nil)
            else { return nil }
            return .unpin
        }
        guard let page = session.htmlOverlay, page.replicaOf == nil, !session.overlayHidden else { return nil }
        let target: OverlayPane = session.focusedPane == .left ? .right : .left
        guard session.paneOverlay(target) == nil, session.remoteOverlays.slot(target) == nil,
              !pageBelongsRemote(session, pane: target) else { return nil }
        return .pin(target)
    }

    /// togglePageSplit moves page `id` between the session-wide slot and a split pane as `pageSplitToggle` says. The page
    /// moves as is: its web view, zoom, scroll and search stay, since the registry keys them by page id.
    @discardableResult public func togglePageSplit(_ id: UUID) -> Bool {
        guard let slot = htmlOverlaySlot(id), let toggle = pageSplitToggle(id) else { return false }
        switch toggle {
        case .pin(let pane): return pinPage(slot.session, to: pane)
        case .unpin: return slot.pane.map { unpinPage(slot.session, from: $0) } ?? false
        }
    }

    private func pinPage(_ session: Session, to pane: OverlayPane) -> Bool {
        guard var page = session.htmlOverlay else { return false }
        let split: PagePin.Split = session.isSplit ? .existing : session.hasSplit ? .shown : .created
        page.pin = PagePin(size: session.overlaySizePercent.map { OverlayFloatingSize(sizePercent: $0, points: session.overlayPoints) },
                           split: split)
        let background = session.overlayBackgroundColor
        if split != .existing { setSplitVisibility(session.id, shown: true, focusesNewSplit: false) }
        guard session.rendersPane(pane) else { return false }
        vacateSessionPageSlot(session)
        session.setPaneOverlay(PaneOverlay(html: page, backgroundColor: background), pane: pane)
        placeWaitingReviews(of: session)
        scheduleTreeChanged()
        return true
    }

    private func unpinPage(_ session: Session, from pane: OverlayPane) -> Bool {
        guard let overlay = session.paneOverlay(pane), var page = overlay.html else { return false }
        let pin = page.pin
        page.pin = nil
        session.setPaneOverlay(nil, pane: pane)
        session.overlaySlotGeneration += 1
        session.overlayExitCode = nil
        session.overlaySizePercent = pin?.size?.sizePercent
        session.overlayPoints = pin?.size?.points ?? OverlayPointSize()
        session.overlayBackgroundColor = overlay.backgroundColor
        session.htmlOverlay = page
        session.overlayActive = true
        undoPinSplit(pin, in: session, pane: pane)
        placeWaitingReviews(of: session)
        scheduleTreeChanged()
        return true
    }

    /// undoPinSplit gives the split back the state it had before `pin` moved a page into `pane`, once that page leaves the
    /// pane by unpin or by closing.
    func undoPinSplit(_ pin: PagePin?, in session: Session, pane: OverlayPane) {
        // after a swap the split role holds the other terminal, which only hiding leaves alone
        switch pin?.split {
        // closeSplitPane would treat a split shell not yet started as the last pane and close the whole session
        case .created where pane == .right: closeSplit(session.id)
        case .created, .shown: setSplitVisibility(session.id, shown: false)
        case .existing, nil: break
        }
    }

    /// vacateSessionPageSlot empties the session-wide slot of a page that moves on, unlike `releaseOverlay`
    /// releasing nothing: the page itself stays open.
    private func vacateSessionPageSlot(_ session: Session) {
        session.overlayActive = false
        session.overlayHidden = false
        session.forgetSessionCoverHolds()
        session.htmlOverlay = nil
        session.overlayCommand = nil
        session.overlayCwd = nil
        session.overlayWait = false
        session.overlaySizePercent = nil
        session.overlayPoints = OverlayPointSize()
        session.overlayBackgroundColor = nil
    }
}

/// PagePinFailure is why `session.overlay.pin` left the page where it was.
public enum PagePinFailure: Error, Equatable, Sendable {
    case unknownSession, noPage, cannotMove

    public var message: String {
        switch self {
        case .unknownSession: "unknown session"
        case .noPage: "no page"
        case .cannotMove: "page cannot move: it is hidden or a review, another Mac opened or shows it, or the other slot is taken"
        }
    }
}

extension AppStore {
    /// setPagePinned pins the session's page into a split pane or puts it back over the session, as the strip's pin
    /// button does, and answers whether it is pinned now. The session-wide page counts first, then a pinned pane page.
    public func setPagePinned(_ sessionID: UUID, mode: ControlToggleMode) -> Result<Bool, PagePinFailure> {
        guard let session = session(withID: sessionID) else { return .failure(.unknownSession) }
        let page: HtmlOverlay
        let pinned: Bool
        if session.htmlOverlayActive, let shown = session.htmlOverlay {
            (page, pinned) = (shown, false)
        } else if let shown = OverlayPane.allCases.compactMap({ session.paneOverlay($0)?.html }).first(where: { $0.pin != nil }) {
            (page, pinned) = (shown, true)
        } else {
            return .failure(.noPage)
        }
        guard mode.desiredValue(current: pinned) != pinned else { return .success(pinned) }
        return togglePageSplit(page.id) ? .success(!pinned) : .failure(.cannotMove)
    }
}
