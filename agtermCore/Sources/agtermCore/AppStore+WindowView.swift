extension AppStore {
    /// Shows `view` in the terminal area. Any selection, even of the already-active session, returns to
    /// `.terminal` (`selectSession` and `selectedSessionID`). Auto-follow is held while a menu view is up, so
    /// it cannot close the view by moving the selection under the user.
    public func setWindowView(_ view: WindowView) {
        guard windowView != view else { return }
        let wasTerminal = windowView == .terminal
        windowView = view
        if wasTerminal {
            suppressAutoFollow()
        } else if view == .terminal {
            resumeAutoFollow()
        }
    }
}
