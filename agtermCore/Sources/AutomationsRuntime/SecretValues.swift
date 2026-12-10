import Foundation
import Security
import agtermCore

/// Where the values of secrets are.
protocol SecretValues: Sendable {
    /// nil when there is none. An error says why the value cannot be read.
    func value(of name: String) throws -> Data?
    func set(_ value: Data, for name: String) throws
    func remove(_ name: String) throws
}

/// Generic passwords in the user's login keychain, which macOS unlocks at login, so a run at night reads them with nobody there. The program
/// that adds an item may read it later without a question; that is why only the background program writes them.
struct KeychainSecrets: SecretValues {
    let service: String

    init(service: String) {
        self.service = service
        // a question nobody answers would hold the run; a read that needs one fails instead
        SecKeychainSetUserInteractionAllowed(false)
    }

    private func query(_ name: String, _ more: [CFString: Any] = [:]) -> CFDictionary {
        ([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name] as [CFString: Any]).merging(more) { $1 } as CFDictionary
    }

    private func failure(_ status: OSStatus) -> AutomationError {
        if status == errSecInteractionNotAllowed || status == errSecAuthFailed {
            return AutomationError("the keychain is locked, or another build of Rydlouka stored the value")
        }
        return AutomationError(SecCopyErrorMessageString(status, nil) as String? ?? "keychain error \(status)")
    }

    func value(of name: String) throws -> Data? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query(name, [kSecReturnData: true]), &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw failure(status) }
        return data
    }

    func set(_ value: Data, for name: String) throws {
        var status = SecItemUpdate(query(name), [kSecValueData: value] as CFDictionary)
        // an item of another build cannot be changed, only replaced
        if status == errSecInteractionNotAllowed || status == errSecAuthFailed {
            SecItemDelete(query(name))
            status = errSecItemNotFound
        }
        if status == errSecItemNotFound { status = SecItemAdd(query(name, [kSecValueData: value, kSecAttrLabel: "Rydlouka secret \(name)"]), nil) }
        guard status == errSecSuccess else { throw failure(status) }
    }

    func remove(_ name: String) throws {
        let status = SecItemDelete(query(name))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }
}

/// Who is at the other end of a connection. Only the app may say that the user allowed a job to read secrets: anything else that reaches
/// the socket could otherwise write a job that prints a secret and allow it too.
struct AppPeer: Sendable {
    private let requirement: String?
    /// Without a signing team the identifier proves little, so the program must also be the one of this bundle.
    private let program: String?

    /// `helper` is this program, beside the app's own in `Contents/MacOS`.
    init(helper: URL? = Bundle.main.executableURL) {
        let folder = helper?.resolvingSymlinksInPath().deletingLastPathComponent()
        guard let folder, folder.lastPathComponent == "MacOS", let app = Bundle(url: folder.deletingLastPathComponent().deletingLastPathComponent()),
              let identifier = app.bundleIdentifier, let main = app.executableURL else {
            (requirement, program) = (nil, nil)
            return
        }
        if let team = Self.ownTeam {
            requirement = "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            program = nil
        } else {
            requirement = "identifier \"\(identifier)\""
            program = main.resolvingSymlinksInPath().path
        }
    }

    func isApp(_ connection: Int32) -> Bool {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        // the kernel gives the token, so the peer cannot pretend to be another process
        guard let requirement, getsockopt(connection, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        var rule: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess,
              SecCodeCheckValidity(code, [], rule) == errSecSuccess else { return false }
        guard let program else { return true }
        var fixed: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed,
              SecCodeCopySigningInformation(fixed, [], &info) == errSecSuccess,
              let path = (info as? [CFString: Any])?[kSecCodeInfoMainExecutable] as? URL else { return false }
        return path.resolvingSymlinksInPath().path == program
    }

    private static var ownTeam: String? {
        var code: SecCode?
        var fixed: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed,
              SecCodeCopySigningInformation(fixed, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String
    }
}
