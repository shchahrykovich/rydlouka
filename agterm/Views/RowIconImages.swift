import AppKit
import Observation
import agtermCore

/// RowIconImages loads the sidebar's custom row icons from this Mac's `IconStore`, and fetches the ones a server
/// window's rows name from that server once. `revision` moves when a fetch lands, so the sidebar re-resolves its rows.
@MainActor
@Observable
final class RowIconImages {
    static let shared = RowIconImages()

    @ObservationIgnored let store = IconStore.standard()
    private(set) var revision = 0
    @ObservationIgnored private var cache: [String: NSImage] = [:]
    @ObservationIgnored private var fetching: Set<String> = []
    /// retryDelay keeps an unanswered fetch from repeating on every sidebar pass.
    @ObservationIgnored var retryDelay = Duration.seconds(30)

    /// image is the 16-point picture for `name`, nil while the file is missing or unreadable.
    func image(named name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        guard let data = store.data(named: name), let image = NSImage(data: data) else { return nil }
        image.isTemplate = false
        image.size = NSSize(width: 16, height: 16)
        let quiet = image.muted(saturation: 0.7)
        cache[name] = quiet
        return quiet
    }

    /// shown is the image a row with `icon` shows for its state and theme: its name when the picture is here, nil
    /// for the built-in glyph. A picture missing in a server window is fetched from `remote`, and the row shows its
    /// built-in glyph until it lands.
    func shown(_ icon: RowIcon?, marked: Bool, dark: Bool, remote: RemoteCatalogActions?) -> String? {
        guard let name = icon?.imageName(marked: marked, dark: dark) else { return nil }
        if image(named: name) != nil { return name }
        if let remote, fetching.insert(name).inserted {
            Task { await fetch(name, from: remote) }
        }
        return nil
    }

    private func fetch(_ name: String, from remote: RemoteCatalogActions) async {
        if let data = await remote.iconImage(named: name), case .success = store.store(data, named: name) {
            fetching.remove(name)
            revision += 1
            return
        }
        try? await Task.sleep(for: retryDelay)
        fetching.remove(name)
    }
}
