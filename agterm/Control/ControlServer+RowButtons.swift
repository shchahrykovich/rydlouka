import agtermCore
import AppKit

/// `workspace.buttons` and `folder.buttons`: the hover buttons of one sidebar row.
extension ControlServer {
    func perform(_ command: RowButtonCommand, on place: RowButtonPlace, target: String?, in scope: ChatScope) async -> ControlResponse {
        do {
            let (store, owner) = try row(place, target: target, in: scope)
            switch command {
            case .list: break
            case .change(let change):
                if let symbol = change.symbol, RowButtonImages.symbol(symbol) == nil {
                    throw RowButtonError(message: "no SF Symbol named \(symbol) on this Mac")
                }
                try store.changeRowButtons(of: owner, change).mapError { RowButtonError(message: $0.message) }.get()
            case .press(let id):
                guard let place = actions.rowPlace(of: owner, in: store),
                      let button = (store.rowButtons(of: owner) ?? RowButton.defaults(for: owner.place)).first(where: { $0.id == id }) else {
                    throw RowButtonError(message: "the row has no button \(id)")
                }
                let session = try await actions.press(button, at: place, in: store, select: false)
                return ControlResponse(ok: true, result: ControlResult(id: session?.uuidString))
            }
            return try answer(owner, in: store)
        } catch {
            return Self.failure(error)
        }
    }

    private func row(_ place: RowButtonPlace, target: String?, in scope: ChatScope) throws -> (AppStore, RowButtonOwner) {
        if place == .folder {
            let (store, folder) = try folder(target ?? "", in: scope)
            return (store, actions.rowButtonOwner(ofFolder: folder.id, in: store))
        }
        var found: (AppStore, UUID)?
        let response = resolver.resolveNamedWorkspace(target, window: scope.window) { store, id in
            found = (store, id)
            return ControlResponse(ok: true)
        }
        guard let found else { throw RowButtonError(message: response.error ?? "no such workspace") }
        guard found.0.takesFoldersAndChannels else { throw RowButtonError(message: "row buttons work only in a window of this Mac") }
        return (found.0, .workspace(found.1))
    }

    private func answer(_ owner: RowButtonOwner, in store: AppStore) throws -> ControlResponse {
        guard let place = actions.rowPlace(of: owner, in: store) else { throw RowButtonError(message: "the row is gone") }
        let (id, name) = switch owner {
        case .workspace: (place.workspace.id, place.workspace.name)
        case .folder(let id): (id, place.folder?.name ?? "")
        }
        let own = store.rowButtons(of: owner)
        let hidden = (own ?? RowButton.defaults(for: owner.place)).filter { button in
            guard let builtin = button.builtin else { return false }
            return AppActions.hiddenInSettings(builtin) || (builtin == .open && place.folder == nil)
        }
        var result = ControlResult(id: id.uuidString)
        result.rowButtons = ControlRowButtons(place: owner.place, id: id.uuidString, name: name, own: own, hidden: hidden.map(\.id))
        return ControlResponse(ok: true, result: result)
    }
}

private extension RowButtonChange {
    var symbol: String? {
        switch self {
        case .add(_, let edit, at: _), .set(_, let edit): if case .symbol(let name) = edit.icon { name } else { nil }
        case .move, .remove, .reset: nil
        }
    }
}
