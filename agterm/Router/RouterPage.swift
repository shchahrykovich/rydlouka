import agtermCore
import AppKit
import RouterServer
import SwiftUI

enum RouterColor {
    static let attention = Color(red: 0.94, green: 0.63, blue: 0.29)
    static let online = Color(red: 0.33, green: 0.75, blue: 0.37)
    static let path = Color(red: 0.36, green: 0.61, blue: 0.94)
}

/// What a window shows of the Router view.
struct RouterPlace: Equatable {
    var folded: Set<String> = []
    /// A new filter shows all it finds, so the folds of the full list wait until the filter is empty.
    var query = "" { didSet { if query != oldValue { foldedFound = [] } } }
    private var foldedFound: Set<String> = []

    var isFiltered: Bool { query.contains { !$0.isWhitespace } }

    func isOpen(_ project: String) -> Bool { !(isFiltered ? foldedFound : folded).contains(project) }

    mutating func toggle(_ project: String) {
        if isFiltered { foldedFound.formSymmetricDifference([project]) } else { folded.formSymmetricDifference([project]) }
    }
}

/// Router: the names of this Mac's dev servers, TCP ports and folders. It only shows them; an agent changes them
/// with `router` commands. Trusting the certificate is the user's own step, so that has a button.
struct RouterPage: View {
    let router: Router
    @Binding var place: RouterPlace
    let actions: AppActions

    var body: some View {
        let nodes = Self.nodes(of: router)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Router").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text(summary(nodes)).font(.system(size: 11.5)).opacity(0.65).accessibilityIdentifier("router-summary")
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if !nodes.isEmpty {
                    PageSearchField(prompt: "Filter", query: $place.query, label: "Filter the routes", identifier: "router-filter")
                }
            }
            .padding(.horizontal, 24)
            .frame(height: 52)
            PageLine()
            if nodes.isEmpty {
                RouterEmptyView()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if let notice = router.notice { RouterNoticeView(notice: notice, router: router).padding(.bottom, 6) }
                        let found = nodes.filter { $0.matches(place.query) }
                        if found.isEmpty {
                            Text("No route matches the filter.").opacity(0.65).padding(.vertical, 8).accessibilityIdentifier("router-nothing-found")
                        }
                        ForEach(projects(found)) { project in
                            RouterProjectView(project: project, isOpen: place.isOpen(project.name), toggle: { place.toggle(project.name) },
                                              session: session, show: actions.show(terminalSession:))
                        }
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.system(size: 13))
        .onAppear { router.watchers += 1 }
        .onDisappear { router.watchers -= 1 }
    }

    /// The notice above the list already names a busy shared port, so the rows keep their notes.
    static func nodes(of router: Router) -> [ControlRouteNode] {
        router.table.routes.map { route in
            var node = router.node(route)
            if route.kind == .http, !router.portsInUse.isEmpty { node.problem = nil }
            return node
        }
    }

    private func summary(_ nodes: [ControlRouteNode]) -> String {
        guard !nodes.isEmpty else { return "Names for dev servers on this Mac" }
        return "\(nodes.count(where: \.online)) of \(nodes.count) \(nodes.count == 1 ? "route" : "routes") online"
    }

    /// The table keeps the routes of a project together.
    private func projects(_ nodes: [ControlRouteNode]) -> [RouterProject] {
        nodes.reduce(into: []) { projects, node in
            if projects.last?.name == node.project {
                projects[projects.count - 1].routes.append(node)
            } else {
                projects.append(RouterProject(name: node.project, routes: [node]))
            }
        }
    }

    /// The session that added the route, while it is open.
    private func session(of node: ControlRouteNode) -> UUID? {
        guard let id = node.session.flatMap(UUID.init(uuidString:)), actions.library.windowID(forSession: id) != nil else { return nil }
        return id
    }
}

extension ControlRouteNode {
    private var isFolder: Bool { target.hasPrefix(RouteTarget.folderScheme) }

    /// The name before and after `.localhost`.
    var nameParts: (host: String, tail: String) {
        let slash = key.firstIndex(of: "/") ?? key.endIndex
        return (String(key[..<slash]), String(kind == .tcp ? address.drop { $0 != ":" } : key[slash...]))
    }

    /// The word beside the name.
    var kindName: String? { kind == .tcp ? "TCP" : isFolder ? "Folder" : nil }

    /// The target as the row shows it.
    var shownTarget: String {
        if isFolder { return (String(target.dropFirst(RouteTarget.folderScheme.count)) as NSString).abbreviatingWithTildeInPath }
        for scheme in ["http://", "tcp://"] where target.hasPrefix(scheme) { return String(target.dropFirst(scheme.count)) }
        return target
    }

    /// Looks in what the row shows.
    func matches(_ query: String) -> Bool {
        PageSearchField.matches(query, in: ["\(nameParts.host).localhost\(nameParts.tail)", kindName ?? "", shownTarget, problem ?? note ?? ""])
    }
}

struct RouterProject: Identifiable {
    let name: String
    var routes: [ControlRouteNode]
    var id: String { name }
}

private struct RouterProjectView: View {
    let project: RouterProject
    let isOpen: Bool
    let toggle: () -> Void
    let session: (ControlRouteNode) -> UUID?
    let show: (UUID) -> Void

    var body: some View {
        let count = "\(project.routes.count(where: \.online)) of \(project.routes.count) online"
        VStack(alignment: .leading, spacing: 2) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                        .frame(width: 12)
                    Text(project.name.uppercased()).kerning(0.36).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(count).fontWeight(.medium).monospacedDigit()
                }
                .font(.system(size: 12, weight: .semibold))
                .opacity(0.72)
                .padding(.leading, 6)
                .padding(.trailing, 12)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(project.name), \(count)")
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier("router-project-\(project.name)")
            if isOpen {
                VStack(spacing: 0) {
                    ForEach(project.routes, id: \.key) { route in
                        VStack(spacing: 0) {
                            if route.key != project.routes.first?.key { PageLine() }
                            RouterRow(route: route, session: session(route), show: show)
                        }
                    }
                }
                .background { RoundedRectangle(cornerRadius: 10).opacity(0.05) }
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(lineWidth: 1).opacity(0.1) }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

private struct RouterRow: View {
    let route: ControlRouteNode
    let session: UUID?
    let show: (UUID) -> Void
    @State private var isHovered = false

    private var opensInBrowser: Bool { route.kind == .http }

    var body: some View {
        HStack(spacing: 12) {
            RouterDot(isOnline: route.online)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Button(action: use) { name }
                        .buttonStyle(.plain)
                        .toolTip(opensInBrowser ? "Open in the browser" : "Copy the address")
                        .accessibilityIdentifier("router-route-\(route.key)")
                    if let kind = route.kindName {
                        Text(kind)
                            .font(.system(size: 10.5, weight: .medium))
                            .opacity(0.85)
                            .padding(.horizontal, 6)
                            .background { RoundedRectangle(cornerRadius: 4).opacity(0.1) }
                    }
                }
                Text("→ " + route.shownTarget).font(.system(size: 11.5, design: .monospaced)).opacity(0.7).truncationMode(.middle)
                if let note {
                    Text(note.text).font(.system(size: 12)).foregroundStyle(note.isProblem ? AnyShapeStyle(RouterColor.attention) : AnyShapeStyle(.foreground))
                        .opacity(note.isProblem ? 1 : 0.7)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            buttons
                .opacity(isHovered ? 1 : 0)
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background { Rectangle().opacity(isHovered ? 0.05 : 0) }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private var name: Text {
        let (host, tail) = route.nameParts
        return Text(host).fontWeight(.semibold) + Text(".localhost").foregroundStyle(.secondary) + Text(tail).foregroundStyle(RouterColor.path)
    }

    private var note: (text: String, isProblem: Bool)? {
        route.problem.map { ($0, true) } ?? route.note.map { ($0, false) }
    }

    private var buttons: some View {
        HStack(spacing: 2) {
            if let session {
                Button { show(session) } label: { RouterIcon(symbol: "terminal") }
                    .toolTip("Go to the session", isShown: isHovered)
                    .accessibilityLabel("Go to the session")
            }
            if opensInBrowser {
                Button(action: use) { RouterIcon(symbol: "arrow.up.right.square") }
                    .toolTip("Open in the browser", isShown: isHovered)
                    .accessibilityLabel("Open in the browser")
            }
            RouterCopyButton(text: route.address, name: "Copy the address", tipShown: isHovered)
        }
        .buttonStyle(.plain)
    }

    private func use() {
        if opensInBrowser, let url = URL(string: route.address) { NSWorkspace.shared.open(url) } else { RouterCopyButton.copy(route.address) }
    }
}

private struct RouterDot: View {
    let isOnline: Bool

    var body: some View {
        Circle()
            .strokeBorder(lineWidth: 1.5)
            .opacity(isOnline ? 0 : 0.6)
            .background { Circle().fill(RouterColor.online).opacity(isOnline ? 1 : 0) }
            .frame(width: 8, height: 8)
            .accessibilityElement()
            .accessibilityLabel(isOnline ? "Online" : "Not answering")
    }
}

private struct RouterIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol).opacity(0.8).frame(width: 26, height: 24).contentShape(Rectangle())
    }
}

/// Copies a text and shows a check mark for a moment.
private struct RouterCopyButton: View {
    let text: String
    let name: String
    var tipShown = true
    @State private var copies = 0
    @State private var isDone = false

    var body: some View {
        Button {
            Self.copy(text)
            copies += 1
        } label: {
            RouterIcon(symbol: isDone ? "checkmark" : "doc.on.doc")
        }
            .buttonStyle(.plain)
            .toolTip(name, isShown: tipShown)
            .accessibilityLabel(name)
            .task(id: copies) {
                guard copies > 0 else { return }
                isDone = true
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { isDone = false }
            }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// What keeps the router from working as it should, above the list.
private struct RouterNoticeView: View {
    let notice: Router.Notice
    let router: Router
    @State private var failure: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isCertificate ? "lock" : "exclamationmark.triangle").foregroundStyle(RouterColor.attention)
            switch notice {
            case let .portsInUse(ports):
                Text(RouterText.inUse(ports) + ".").padding(.vertical, 5)
                Spacer(minLength: 0)
            case .certificateNotTrusted:
                VStack(alignment: .leading, spacing: 2) {
                    Self.trustText
                    if let failure {
                        Text(failure).foregroundStyle(RouterColor.attention).accessibilityIdentifier("router-trust-failure")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                trustButton
            }
        }
        .font(.system(size: 12.5))
        .padding(.vertical, 8)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .background { RoundedRectangle(cornerRadius: 8).fill(RouterColor.attention.opacity(0.12)) }
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(RouterColor.attention.opacity(0.35)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("router-notice")
    }

    private var trustButton: some View {
        Button(action: trust) {
            Text("Trust Certificate…")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background { RoundedRectangle(cornerRadius: 6).fill(RouterColor.attention) }
                .contentShape(Rectangle())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .disabled(router.isAskingForTrust)
        .opacity(router.isAskingForTrust ? 0.5 : 1)
        .accessibilityIdentifier("router-trust")
    }

    private func trust() {
        failure = nil
        Task {
            do {
                try await router.trustCertificate()
            } catch {
                failure = (error as? RouterFailure)?.message ?? error.localizedDescription
            }
        }
    }

    /// Joined from texts: a `+` between strings would turn the styled parts into their debug description.
    private static var trustText: Text {
        Text("Browsers warn on ") + Text("https://").font(.system(size: 11.5, design: .monospaced))
            + Text(" names until you trust the router certificate. macOS asks for your password once.")
    }

    private var isCertificate: Bool { notice == .certificateNotTrusted }
}

private struct RouterEmptyView: View {
    private static let requests = ["Start npm run dev and give it a name", "Make an HTML report and host it"]

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: WindowView.router.symbolName).font(.system(size: 30, weight: .light)).opacity(0.5).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("No routes yet").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text("A route gives a dev server a name: \(code("site.localhost")) instead of \(code("localhost:5173")).").opacity(0.7)
            }
            VStack(spacing: 8) {
                ForEach(Self.requests, id: \.self) { request in
                    HStack(spacing: 10) {
                        Text("Ask Claude").opacity(0.65).frame(width: 72, alignment: .leading)
                        Text("“\(request)”").frame(maxWidth: .infinity, alignment: .leading)
                        RouterCopyButton(text: request, name: "Copy the request")
                    }
                    .padding(.leading, 14)
                    .padding([.trailing, .vertical], 8)
                    .background { RoundedRectangle(cornerRadius: 8).opacity(0.05) }
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(lineWidth: 1).opacity(0.1) }
                }
            }
            .frame(maxWidth: 480)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func code(_ text: String) -> Text { Text(text).font(.system(size: 12, design: .monospaced)) }
}
