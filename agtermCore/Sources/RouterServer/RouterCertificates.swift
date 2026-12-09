import agtermCore
import Crypto
import Foundation
import NIOConcurrencyHelpers
import NIOSSL
import Security
import SwiftASN1
import X509

/// The router's certificate authority and the certificates it signs, one per name, made when a browser first asks.
/// The authority can sign only names under `.localhost`, so a stolen key is worth nothing elsewhere.
public final class RouterCertificates: Sendable {
    public enum Problem: Error, Equatable {
        /// The folder is there but cannot be used. It is never replaced by itself: the user trusted that certificate.
        case broken(String)

        public var message: String {
            switch self {
            case .broken(let reason): "the router certificate cannot be used: \(reason)"
            }
        }
    }

    private static let day: TimeInterval = 86_400
    private static let leafDays: TimeInterval = 90
    /// A cached certificate is made again at this age, long before it expires.
    private static let leafReuse: TimeInterval = 60 * day

    /// The authority's certificate, which the user trusts once.
    public let certificateFile: URL
    private let authority: Certificate
    private let key: Certificate.PrivateKey
    private let contexts = NIOLockedValueBox<[String: (context: NIOSSLContext, made: Date)]>([:])

    /// Loads the authority from `directory`, or makes it when the folder does not exist.
    public init(directory: URL, now: Date = Date()) throws {
        certificateFile = directory.appendingPathComponent("ca.pem")
        let keyFile = directory.appendingPathComponent("ca.key")
        if FileManager.default.fileExists(atPath: directory.path) {
            do {
                key = try Certificate.PrivateKey(pemEncoded: String(contentsOf: keyFile, encoding: .utf8))
                authority = try Certificate(pemEncoded: String(contentsOf: certificateFile, encoding: .utf8))
            } catch {
                throw Problem.broken((error as NSError).domain == NSCocoaErrorDomain ? error.localizedDescription : "\(error)")
            }
            guard authority.publicKey == key.publicKey else { throw Problem.broken("ca.pem and ca.key do not belong together") }
        } else {
            let signingKey = P256.Signing.PrivateKey()
            key = Certificate.PrivateKey(signingKey)
            authority = try Self.makeAuthority(key: key, id: signingKey.publicKey.rawRepresentation.prefix(4), now: now)
            try Self.save(authority, signingKey, to: directory)
        }
    }

    private static func makeAuthority(key: Certificate.PrivateKey, id: Data, now: Date) throws -> Certificate {
        let name = try DistinguishedName {
            CommonName("Rydlouka Router CA \(id.map { String(format: "%02x", $0) }.joined())")
            OrganizationName("Rydlouka")
        }
        return try Certificate(
            version: .v3, serialNumber: .init(), publicKey: key.publicKey,
            notValidBefore: now - day, notValidAfter: now + 3_650 * day, issuer: name, subject: name,
            extensions: Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(digitalSignature: true, keyCertSign: true, cRLSign: true))
                Critical(NameConstraints(permittedDNSDomains: [LocalRoute.domain]))
                SubjectKeyIdentifier(hash: key.publicKey)
            },
            issuerPrivateKey: key)
    }

    /// Writes both files into a folder of their own and renames it, so `directory` holds both or does not exist.
    private static func save(_ certificate: Certificate, _ key: P256.Signing.PrivateKey, to directory: URL) throws {
        let files = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let temporary = parent.appendingPathComponent(".\(directory.lastPathComponent)-\(UUID().uuidString)")
        defer { try? files.removeItem(at: temporary) }
        try files.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let keyFile = temporary.appendingPathComponent("ca.key")
        guard files.createFile(atPath: keyFile.path, contents: Data(key.pemRepresentation.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: keyFile.path])
        }
        try Data(certificate.serializeAsPEM().pemString.utf8).write(to: temporary.appendingPathComponent("ca.pem"))
        try files.moveItem(at: temporary, to: directory)
    }

    /// A certificate for exactly one name.
    func leaf(for name: String, now: Date = Date()) throws -> (certificate: Certificate, key: P256.Signing.PrivateKey) {
        let signingKey = P256.Signing.PrivateKey()
        let certificate = try Certificate(
            version: .v3, serialNumber: .init(), publicKey: .init(signingKey.publicKey),
            notValidBefore: now - 3_600, notValidAfter: now + Self.leafDays * Self.day, issuer: authority.subject,
            // a common name is at most 64 characters, so the name is only in the alternative names
            subject: DistinguishedName { OrganizationName("Rydlouka") },
            extensions: Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames([.dnsName(name)])
                AuthorityKeyIdentifier(keyIdentifier: try authority.extensions.subjectKeyIdentifier?.keyIdentifier)
            },
            issuerPrivateKey: key)
        return (certificate, signingKey)
    }

    /// The TLS setup for a name; the caller has checked that a route serves it.
    func context(for name: String, now: Date = Date()) throws -> NIOSSLContext {
        if let cached = contexts.withLockedValue({ $0[name] }), now.timeIntervalSince(cached.made) < Self.leafReuse { return cached.context }
        let leaf = try leaf(for: name, now: now)
        let chain = try [leaf.certificate, authority].map { certificate in
            var serializer = DER.Serializer()
            try serializer.serialize(certificate)
            return try NIOSSLCertificateSource.certificate(NIOSSLCertificate(bytes: serializer.serializedBytes, format: .der))
        }
        let key = try NIOSSLPrivateKey(bytes: Array(leaf.key.derRepresentation), format: .der)
        var configuration = TLSConfiguration.makeServerConfiguration(certificateChain: chain, privateKey: .privateKey(key))
        configuration.minimumTLSVersion = .tlsv12
        configuration.applicationProtocols = ["http/1.1"]
        let context = try NIOSSLContext(configuration: configuration)
        contexts.withLockedValue { $0[name] = (context, now) }
        return context
    }

    /// Whether this Mac accepts the router's certificates. Reads the keychain, so never call it on the main thread.
    public func isTrusted() -> Bool {
        evaluate(name: "\(LocalRoute.listHost).\(LocalRoute.domain)", anchors: nil) == nil
    }

    /// Why macOS refuses a certificate for `name`, or nil. `anchors` stand in for the user's trust settings in tests.
    func evaluate(name: String, anchors: [SecCertificate]?) -> String? {
        do {
            let leaf = try SecCertificate.makeWithCertificate(leaf(for: name).certificate)
            let root = try SecCertificate.makeWithCertificate(authority)
            var trust: SecTrust?
            guard SecTrustCreateWithCertificates([leaf, root] as CFArray, SecPolicyCreateSSL(true, name as CFString), &trust) == errSecSuccess,
                  let trust else { return "no trust object" }
            SecTrustSetNetworkFetchAllowed(trust, false)
            if let anchors { SecTrustSetAnchorCertificates(trust, anchors as CFArray) }
            var error: CFError?
            return SecTrustEvaluateWithError(trust, &error) ? nil : error?.localizedDescription ?? "refused"
        } catch {
            return "\(error)"
        }
    }

    func authorityForTests() throws -> SecCertificate { try .makeWithCertificate(authority) }
}

/// Asks macOS to trust the router's certificate for this user. macOS shows its own password dialog.
public enum CertificateTrust {
    public static func add(_ certificateFile: URL) throws {
        let keychain = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keychains/login.keychain-db")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["add-trusted-cert", "-r", "trustRoot", "-p", "ssl", "-k", keychain.path, certificateFile.path]
        let output = Pipe()
        process.standardError = output
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let text = String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Refused(reason: text.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    public struct Refused: Error {
        public let reason: String
    }
}
