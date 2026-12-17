import Foundation

extension AppStore {
    /// recordClosedPage keeps `page`, closed in `session`, for Reopen. A page that answered its caller is left out: it
    /// was a question, and showing it again would ask nobody.
    func recordClosedPage(_ page: HtmlOverlay, in session: Session, sizePercent: Int?) {
        guard let onPageClosed, HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome != .submitted,
              let closed = ClosedPage(page: page, session: session, sizePercent: sizePercent) else { return }
        onPageClosed(closed)
    }
}
