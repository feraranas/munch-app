import Foundation
import Security

/// Persistent storage for the staff session (JWT + identity).
/// Backed by Keychain in the app, in-memory in tests.
public protocol SessionStoring: Sendable {
    func load() async throws -> StaffSession?
    func save(_ session: StaffSession) async throws
    func clear() async throws
}

public enum SessionStoreError: Error, Equatable {
    /// Keychain or storage backend returned an unexpected status.
    case unhandled(status: Int)
    case corrupt
}

/// Actor-backed store for previews and tests. No Keychain involved,
/// per the testing rule that the suite runs without Keychain.
public actor InMemorySessionStore: SessionStoring {
    private var stored: StaffSession?

    public init() {}

    public func load() throws -> StaffSession? { stored }
    public func save(_ session: StaffSession) { stored = session }
    public func clear() { stored = nil }
}

/// Keychain-backed session store. The token is a secret (it *is* the
/// credential), so it must not live in UserDefaults.
/// Note: unit tests avoid this type; it is exercised on device/simulator runs.
public struct KeychainSessionStore: SessionStoring, Sendable {
    private let service: String
    private let account: String

    public init(service: String = "com.munch.pos", account: String = "staff-session") {
        self.service = service
        self.account = account
    }

    public func load() async throws -> StaffSession? {
        var query = baseQuery
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw SessionStoreError.corrupt }
            return try? JSONDecoder().decode(StaffSession.self, from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw SessionStoreError.unhandled(status: Int(status))
        }
    }

    public func save(_ session: StaffSession) async throws {
        let data = try JSONEncoder().encode(session)

        // Update attributes must not contain kSecClass — it is a search key,
        // and passing it makes securityd reject the call with
        // "attribute class not found in class genp" (-25303).
        let updateAttributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)

        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw SessionStoreError.unhandled(status: Int(addStatus))
            }
        default:
            throw SessionStoreError.unhandled(status: Int(status))
        }
    }

    public func clear() async throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SessionStoreError.unhandled(status: Int(status))
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
