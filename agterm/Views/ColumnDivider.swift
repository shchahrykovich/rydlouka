import SwiftUI

/// A 1px themed vertical separator with a wider invisible drag handle that resizes the column before it: the sidebar,
/// or the file list of the folder view. Taking it off screen mid-drag drops the pointer state with the view.
struct ColumnDivider<Space: CoordinateSpaceProtocol>: View {
    let color: Color
    /// The space whose left edge the resized column starts at.
    let space: Space
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    @State private var isHovered = false
    @State private var isDragging = false

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 12)
                    .background(SidebarHandle())
                    .contentShape(Rectangle())
                    // per MOVE, not just on entry: the handle overhangs the terminal, whose surface re-asserts
                    // its own shape on every move, and one set on entry cannot hold against it (issue #324).
                    .onContinuousHover { phase in
                        switch phase {
                        case .active:
                            isHovered = true
                            setCursor()
                        case .ended:
                            isHovered = false
                            // a drag past the width clamp leaves the handle under the pointer; the drag's own
                            // re-assert owns the cursor until release.
                            if !isDragging { NSCursor.arrow.set() }
                        }
                    }
                    .gesture(
                        // width comes from the absolute cursor X, NOT accumulated translation: the divider
                        // moves with the width, so translation feeds back on itself and the line flickers.
                        DragGesture(minimumDistance: 1, coordinateSpace: space)
                            .onChanged { value in
                                isDragging = true
                                onDrag(value.location.x)
                                // past the clamp the divider stops following the pointer, which ends up over
                                // live terminal with no hover event left to repaint ↔.
                                setCursor()
                            }
                            // persist the new width once, on release, not on every drag tick.
                            .onEnded { _ in
                                isDragging = false
                                if !isHovered { NSCursor.arrow.set() }
                                onEnd()
                            }
                    )
            }
    }

    /// Paint ↔ for the handle, then once more on the next runloop turn: a cursor replacement still
    /// lands after this synchronous `.set()` returns — SwiftUI hosts the terminal surface and resets the
    /// cursor as the mouse moves (see `GhosttySurfaceView.cursorUpdate`) — so a single set loses the race.
    /// The deferred pass re-reads `isHovered` rather than capturing it, so a re-assert arriving after
    /// the pointer left cannot strand ↔ over live terminal text.
    private func setCursor() {
        NSCursor.resizeLeftRight.set()
        DispatchQueue.main.async {
            guard isHovered || isDragging else { return }
            NSCursor.resizeLeftRight.set()
        }
    }
}
