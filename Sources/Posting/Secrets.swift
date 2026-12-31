import CryptoKit
import Foundation
import Security

/// Where tokens and client secrets are kept. Nothing outside this module can
/// read one: what others see of an account is in `AccountBook`.
public protocol SecretStore: Sendable {
    func read(_ name: String) throws -> Data?
    func write(_ name: String, _ data: Data) throws
    func remove(_ name: String) throws
}

extension SecretStore {
    func value<T: Decodable>(_ name: String, _ type: T.Type = T.self) throws -> T? {
        try read(name).map { try JSONDecoder().decode(T.self, from: $0) }
    }

    func set(_ name: String, _ value: some Encodable) throws { try write(name, JSONEncoder().encode(value)) }
}

/// The login keychain. macOS lets only the program that made an item read it,
/// and knows a program by its signature, so a build signed with the same
/// certificate finds its sign-ins again.
public struct KeychainStore: SecretStore {
    let service: String

    /// `home`: a settings folder other than the usual one gets items of its
    /// own, so a test never sees the real accounts.
    public init(home: URL? = nil) {
        let digest = home.map { SHA256.hash(data: Data($0.standardizedFileURL.path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }
        service = "app.bombilla.accounts" + (digest.map { ".\($0)" } ?? "")
    }

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
    }

    public func read(_ name: String) throws -> Data? {
        var q = query(name), out: CFTypeRef?
        q[kSecReturnData as String] = true
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.problem(status) }
        return out as? Data
    }

    public func write(_ name: String, _ data: Data) throws {
        let new = [kSecValueData as String: data]
        var status = SecItemUpdate(query(name) as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(name).merging(new) { $1 }
            q[kSecAttrLabel as String] = "Bombilla: \(name)"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.problem(status) }
    }

    public func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.problem(status) }
    }

    private static func problem(_ status: OSStatus) -> PostProblem {
        PostProblem(.keychain, "the Keychain said no: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"). If macOS asks whether Bombilla may use its own item, choose Always Allow")
    }
}

/// Secrets that end with the process, for tests.
public final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String: Data] = [:]
    public init() {}
    public func read(_ name: String) -> Data? { lock.withLock { all[name] } }
    public func write(_ name: String, _ data: Data) { lock.withLock { all[name] = data } }
    public func remove(_ name: String) { lock.withLock { all[name] = nil } }
    public var names: [String] { lock.withLock { all.keys.sorted() } }
}

/// The two halves of a developer app's key.
struct AppKeys: Codable, Sendable { var id: String, secret: String }

/// What a sign-in gives. Never leaves this module and the Keychain.
struct Tokens: Codable, Sendable, Equatable {
    var access: String
    var refresh: String?
    var expires: Date?
    /// Instagram: the Facebook login the Page's own token came from, to end it
    /// at sign-out, and whose it is. One login can serve several accounts.
    var login: String?
    var person: String?
}
