import AppKit

/// The symbols a page or terminal app can have in the sidebar; `resource set --symbol` takes any other SF Symbol too.
@MainActor
enum ResourceSymbols {
    static let choices: [(name: String, title: String)] = [
        ("globe", "Globe"), ("chart.bar", "Chart"), ("chart.line.uptrend.xyaxis", "Trend"), ("gauge.with.needle", "Gauge"),
        ("terminal", "Terminal"), ("server.rack", "Server"), ("network", "Network"), ("externaldrive", "Drive"),
        ("cylinder.split.1x2", "Database"), ("cloud", "Cloud"), ("shippingbox", "Box"), ("hammer", "Build"),
        ("gearshape", "Gear"), ("bolt", "Bolt"), ("play", "Play"), ("arrow.triangle.2.circlepath", "Sync"),
        ("archivebox", "Archive"), ("book", "Book"), ("doc.text", "Document"), ("folder", "Folder"),
        ("cart", "Cart"), ("creditcard", "Card"), ("dollarsign.circle", "Money"), ("tag", "Tag"),
        ("envelope", "Mail"), ("bubble.left", "Chat"), ("calendar", "Calendar"), ("clock", "Clock"),
        ("photo", "Picture"), ("film", "Film"), ("music.note", "Music"), ("eye", "Eye"),
        ("ladybug", "Bug"), ("flask", "Flask"), ("star", "Star"), ("heart", "Heart"),
    ]

    private static var icons: [String: NSImage] = [:]

    /// The symbol at the size of the sidebar's other icons; filled marks a flagged session.
    static func icon(_ name: String, filled: Bool = false) -> NSImage? {
        let key = filled ? "\(name).fill" : name
        if let known = icons[key] { return known }
        let image = (NSImage(systemSymbolName: key, accessibilityDescription: nil) ?? NSImage(systemSymbolName: name, accessibilityDescription: nil))?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        image?.isTemplate = true
        icons[key] = image
        return image
    }
}
