import Observation
import ServiceManagement

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// Settings ▸ General's Open at login. macOS owns the state, so it is read back from the service rather
/// than saved in `settings.json`: the user can also change it in System Settings ▸ Login Items.
@MainActor
@Observable
final class LaunchAtLogin {
    static let shared = LaunchAtLogin(service: SMAppService.mainApp)

    private let service: any LoginItemService
    private(set) var isEnabled = false
    private(set) var needsApproval = false
    private(set) var failure: String?

    init(service: any LoginItemService) {
        self.service = service
        refresh()
    }

    func refresh() {
        let status = service.status
        isEnabled = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try service.register() } else { try service.unregister() }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        refresh()
    }
}
