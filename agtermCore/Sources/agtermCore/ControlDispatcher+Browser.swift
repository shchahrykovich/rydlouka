extension ControlDispatcher {
    /// The `browser.*` commands are app-global: one saved store and one link-open setting serve every
    /// window, so a target or `--window` is refused before any action runs.
    func dispatchBrowserCommand(_ request: ControlRequest) async -> ControlResponse {
        if request.target != nil || request.args?.window != nil {
            return ControlResponse(ok: false, error: "\(request.cmd.rawValue) takes no target or --window")
        }
        guard request.cmd == .browserLinks else { return await actions.clearBrowser() }
        guard let raw = request.args?.mode else { return actions.linkOpenMode(nil) }
        guard let mode = LinkOpenMode(rawValue: raw) else {
            return ControlResponse(ok: false, error: "invalid link mode: \(raw)")
        }
        return actions.linkOpenMode(mode)
    }

    /// `page.style` is app-global like `browser.links`: Settings ▸ Pages holds one style for every window.
    func dispatchPageStyle(_ request: ControlRequest) -> ControlResponse {
        if request.target != nil || request.args?.window != nil {
            return ControlResponse(ok: false, error: "page.style takes no target or --window")
        }
        let raw = request.args?.pageStyle ?? ControlPageStyle()
        var change = PageStyle.Change()
        if let error = Self.pagePart(raw.tone, "tone", into: &change.tone)
            ?? Self.pagePart(raw.width, "width", into: &change.width)
            ?? Self.pagePart(raw.font, "font", into: &change.font)
            ?? Self.pagePart(raw.size, "size", into: &change.size) {
            return ControlResponse(ok: false, error: error)
        }
        return actions.pageStyle(change)
    }

    /// pagePart parses one raw part into `part` and returns the refusal for a value this build does not know.
    private static func pagePart<Part: RawRepresentable & CaseIterable>(
        _ value: String?, _ name: String, into part: inout Part?
    ) -> String? where Part.RawValue == String {
        guard let value else { return nil }
        guard let parsed = Part(rawValue: value) else {
            return "invalid \(name): \(value) (expected \(Part.allCases.map(\.rawValue).joined(separator: ", ")))"
        }
        part = parsed
        return nil
    }
}
