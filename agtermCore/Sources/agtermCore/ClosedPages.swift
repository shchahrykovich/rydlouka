import Foundation

/// ClosedPage is a page overlay the user closed, kept so Reopen can show it again over the current session.
/// A page another host opened (a replica) keeps that host's path and the row it covered: only that host can read the
/// file, so its reopen is a click forwarded to that row.
public struct ClosedPage: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case file, url, image, markdown, text, document, pdf, files
    }

    public let id: UUID
    public let closedAt: Date
    public let kind: Kind
    /// path is the file or folder the page showed, on `host` when one is set; nil for a URL page.
    public let path: String?
    public let url: URL?
    public let line: Int?
    /// grantRoot is an HTML file page's `--cwd`.
    public let grantRoot: String?
    /// sizePercent is the size the page floated at, nil for full size.
    public let sizePercent: Int?
    public let navigation: Bool
    public let javascript: Bool
    public let acceptFiles: Bool
    public let chromeless: Bool
    public let persistent: Bool
    public let browse: Bool
    /// fileDrops, esc and ctrlTab are nil in an entry of an older build, which must still load.
    public let fileDrops: Bool?
    public let esc: PageEscape?
    public let ctrlTab: Bool?
    /// host is where a replica's file lives; nil for a page this Mac read itself.
    public let host: String?
    /// session is the row a replica covered, where its reopen is forwarded.
    public let session: UUID?
    /// title names the page in menus: its file name or origin.
    public let title: String

    public init(id: UUID = UUID(), closedAt: Date = Date(), kind: Kind, path: String?, url: URL? = nil, line: Int? = nil,
                grantRoot: String? = nil, sizePercent: Int?, navigation: Bool = false, javascript: Bool = false,
                acceptFiles: Bool = false, chromeless: Bool = false, persistent: Bool = false, browse: Bool = false,
                fileDrops: Bool? = nil, esc: PageEscape? = nil, ctrlTab: Bool? = nil,
                host: String? = nil, session: UUID? = nil, title: String) {
        self.id = id
        self.closedAt = closedAt
        self.kind = kind
        self.path = path
        self.url = url
        self.line = line
        self.grantRoot = grantRoot
        self.sizePercent = sizePercent
        self.navigation = navigation
        self.javascript = javascript
        self.acceptFiles = acceptFiles
        self.chromeless = chromeless
        self.persistent = persistent
        self.browse = browse
        self.fileDrops = fileDrops
        self.esc = esc
        self.ctrlTab = ctrlTab
        self.host = host
        self.session = session
        self.title = title
    }

    /// init describes `page` as it closed in `session`, nil for a page that cannot be shown again.
    @MainActor public init?(page: HtmlOverlay, session: Session, sizePercent: Int?) {
        let kind: Kind, path: String?
        var url: URL?, line: Int?, grantRoot: String?
        switch page.source {
        case .file(let file, let grant): (kind, path, grantRoot) = (.file, file, grant)
        case .url(let address): (kind, path, url) = (.url, nil, address)
        case .image(let file): (kind, path) = (.image, file)
        case .markdown(let file): (kind, path) = (.markdown, file)
        case .text(let file, let at): (kind, path, line) = (.text, file, at)
        case .document(let file): (kind, path) = (.document, file)
        case .pdf(let file): (kind, path) = (.pdf, file)
        case .files(let root):
            // a forwarded click opens a file there, never a folder
            guard page.replicaOf == nil else { return nil }
            (kind, path) = (.files, page.filesRoot ?? root)
        case .unreadable, .review: return nil
        case .replica(let file, let content):
            path = file
            switch content {
            case .html, .document: kind = .document
            case .image: kind = .image
            case .markdown: kind = .markdown
            case .text(let at): (kind, line) = (.text, at)
            case .pdf: kind = .pdf
            }
        }
        let replica = page.replicaOf != nil
        if replica && session.remoteHost == nil { return nil }
        self.init(kind: kind, path: path, url: url, line: line, grantRoot: grantRoot, sizePercent: sizePercent,
                  navigation: page.navigation, javascript: page.javascript, acceptFiles: page.acceptFiles,
                  chromeless: page.chromeless, persistent: page.persistent, browse: page.browse,
                  fileDrops: page.fileDrops ? true : nil, esc: page.esc, ctrlTab: page.ctrlTab ? true : nil,
                  host: replica ? session.remoteHost : nil, session: replica ? session.id : nil, title: page.identity)
    }

    /// subtitle is the page's folder, host or full address in a menu, nil for none.
    public var subtitle: String? {
        if let url { return url.absoluteString }
        guard let path else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        if let host { return "\(host):\(folder)" }
        let home = NSHomeDirectory()
        return folder == home || folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder
    }

    /// samePage says whether `other` shows the same thing, so a later close replaces the earlier entry.
    func samePage(_ other: ClosedPage) -> Bool {
        kind == other.kind && path == other.path && url == other.url && host == other.host
    }
}

/// ClosedPageStore keeps the closed pages, newest first, in a file of their own: `recent-closed.json` decodes its kinds
/// as a closed set, and an older build reading a page there would drop its whole list.
public struct ClosedPageStore: Sendable {
    private let fileURL: URL
    private let limit: Int

    public init(directory: URL = PersistenceStore.defaultDirectory, fileName: String = "closed-pages.json", limit: Int = 20) {
        fileURL = directory.appendingPathComponent(fileName)
        self.limit = max(1, limit)
    }

    public func load() -> [ClosedPage] {
        guard let data = try? Data(contentsOf: fileURL),
              let pages = try? JSONDecoder.closedPages.decode([ClosedPage].self, from: data) else { return [] }
        return Array(pages.prefix(limit))
    }

    public func record(_ page: ClosedPage) {
        var pages = load()
        pages.removeAll { $0.id == page.id || $0.samePage(page) }
        pages.insert(page, at: 0)
        save(Array(pages.prefix(limit)))
    }

    public func remove(_ id: UUID) {
        save(load().filter { $0.id != id })
    }

    public func clear() {
        save([])
    }

    private func save(_ pages: [ClosedPage]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .secondsSince1970
            try encoder.encode(pages).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("agterm: save closed pages failed: %@", String(describing: error))
        }
    }
}

private extension JSONDecoder {
    static var closedPages: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

extension ControlRecentItem {
    /// pageKind is the kind of a closed page's entry; its id is the page entry's own.
    public static let pageKind = "page"

    public init(_ page: ClosedPage) {
        self.init(id: page.id.uuidString, kind: Self.pageKind, title: page.title, subtitle: page.subtitle,
                  closedAt: page.closedAt.timeIntervalSince1970, workspaceID: "", sessionIDs: page.session.map { [$0.uuidString] } ?? [],
                  host: page.host)
    }

    /// merged(_:remote:pages:) is `merged(_:remote:)` with the closed pages, newest first.
    public static func merged(_ items: [RecentClosedItem], remote: [RemoteRecentClosedItem], pages: [ClosedPage]) -> [ControlRecentItem] {
        guard !pages.isEmpty else { return merged(items, remote: remote) }
        return (merged(items, remote: remote) + pages.map(ControlRecentItem.init)).sorted { $0.closedAt > $1.closedAt }
    }
}

extension RecentClosedTarget {
    /// resolve over the closed pages too: the newest of the three lists when `target` is nil, else the one id that matches.
    public static func resolve(_ target: String?, in items: [RecentClosedItem], remote: [RemoteRecentClosedItem],
                               pages: [ClosedPage]) -> Result<RecentClosedChoice, RecentClosedTargetError> {
        guard !pages.isEmpty else { return resolve(target, in: items, remote: remote) }
        guard let target else {
            let newestSession = max(items.first?.closedAt ?? .distantPast, remote.first?.closedAt ?? .distantPast)
            if pages[0].closedAt > newestSession || (items.isEmpty && remote.isEmpty) { return .success(.page(pages[0].id)) }
            return resolve(nil, in: items, remote: remote)
        }
        let resolution = ControlResolve.resolve(target, candidates: items.map(\.id) + remote.map(\.id) + pages.map(\.id), active: nil)
        guard case .resolved(let id) = resolution else {
            return .failure(RecentClosedTargetError(
                ControlResolve.errorMessage(noun: "recent item", target: target, resolution: resolution)))
        }
        if pages.contains(where: { $0.id == id }) { return .success(.page(id)) }
        return .success(remote.contains { $0.id == id } ? .remote(id) : .local(id))
    }
}
