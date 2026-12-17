import Foundation

extension WindowLibrary {
    func recordClosedPage(_ page: ClosedPage) {
        closedPageStore.record(page)
        closedPages = closedPageStore.load()
    }

    /// takeClosedPage removes entry `id` and answers it, as a reopen does before it shows the page; nil when gone.
    public func takeClosedPage(_ id: UUID) -> ClosedPage? {
        guard let page = closedPages.first(where: { $0.id == id }) else { return nil }
        closedPageStore.remove(id)
        closedPages = closedPageStore.load()
        return page
    }

    public func clearClosedPages() {
        closedPageStore.clear()
        closedPages = closedPageStore.load()
    }
}
