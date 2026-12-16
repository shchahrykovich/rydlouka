import Foundation

/// The sidebar row a set of buttons belongs to.
public enum RowButtonOwner: Equatable, Sendable {
    case workspace(UUID)
    case folder(UUID)

    public var place: RowButtonPlace {
        switch self {
        case .workspace: .workspace
        case .folder: .folder
        }
    }
}

extension AppStore {
    /// The row's own buttons, nil while it shows the default ones.
    public func rowButtons(of owner: RowButtonOwner) -> [RowButton]? {
        switch owner {
        case .workspace(let id): workspaces.first { $0.id == id }?.buttons
        case .folder(let id): folder(withID: id)?.folder.buttons
        }
    }

    public func changeRowButtons(of owner: RowButtonOwner, _ change: RowButtonChange) -> Result<Void, RowButtonRefusal> {
        guard takesFoldersAndChannels else { return .failure(RowButtonRefusal("row buttons change only in a window of this Mac")) }
        let before = rowButtons(of: owner)
        return change.applied(to: before, on: owner.place).map { after in
            guard after != before else { return }
            switch owner {
            case .workspace(let id):
                guard let index = namedWorkspaceIndex(of: id) else { return }
                workspaces[index].buttons = after
            case .folder(let id):
                guard let index = workspaces.firstIndex(where: { $0.folders.contains { $0.id == id } }),
                      let position = workspaces[index].folders.firstIndex(where: { $0.id == id }) else { return }
                workspaces[index].folders[position].buttons = after
            }
            save()
            scheduleTreeChanged()
        }
    }
}
