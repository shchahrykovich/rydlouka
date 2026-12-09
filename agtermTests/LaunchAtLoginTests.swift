import ServiceManagement
import XCTest
@testable import agterm

@MainActor
final class LaunchAtLoginTests: XCTestCase {
    private final class FakeService: LoginItemService {
        var status: SMAppService.Status = .notRegistered
        var refusal: Error?

        func register() throws {
            if let refusal { throw refusal }
            status = .enabled
        }

        func unregister() throws {
            if let refusal { throw refusal }
            status = .notRegistered
        }
    }

    func testTurningItOnAndOffFollowsTheService() {
        let service = FakeService()
        let login = LaunchAtLogin(service: service)
        XCTAssertFalse(login.isEnabled)
        login.setEnabled(true)
        XCTAssertTrue(login.isEnabled)
        login.setEnabled(false)
        XCTAssertFalse(login.isEnabled)
        XCTAssertNil(login.failure)
    }

    func testAnItemWaitingForApprovalReadsOnAndAsksForIt() {
        let service = FakeService()
        service.status = .requiresApproval
        let login = LaunchAtLogin(service: service)
        XCTAssertTrue(login.isEnabled)
        XCTAssertTrue(login.needsApproval)
    }

    func testAChangeMadeInSystemSettingsShowsOnRefresh() {
        let service = FakeService()
        let login = LaunchAtLogin(service: service)
        service.status = .enabled
        login.refresh()
        XCTAssertTrue(login.isEnabled)
    }

    func testARefusalIsReportedAndTheSwitchKeepsTheRealState() {
        let service = FakeService()
        service.refusal = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        let login = LaunchAtLogin(service: service)
        login.setEnabled(true)
        XCTAssertFalse(login.isEnabled)
        XCTAssertEqual(login.failure, "Operation not permitted")
    }
}
