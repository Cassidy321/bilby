import Foundation
import Security
import os

public protocol KeyStore: Sendable {
    func key(for account: UUID) throws -> String?
    func setKey(_ key: String, for account: UUID) throws
    func removeKey(for account: UUID) throws
    func accounts() throws -> [UUID]
}

public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

public struct KeychainKeyStore: KeyStore {
    private let service: String

    public init(service: String = "io.github.cassidy321.bilby.engine-key") {
        self.service = service
    }

    public func key(for account: UUID) throws -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    public func setKey(_ key: String, for account: UUID) throws {
        let data = Data(key.utf8)
        let status = SecItemUpdate(baseQuery(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var query = baseQuery(account)
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let added = SecItemAdd(query as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    public func removeKey(for account: UUID) throws {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    public func accounts() throws -> [UUID] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let list = items as? [[String: Any]] else { throw KeychainError(status: status) }
        return list.compactMap { ($0[kSecAttrAccount as String] as? String).flatMap(UUID.init(uuidString:)) }
    }

    private func baseQuery(_ account: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.uuidString,
        ]
    }
}

public final class MemoryKeyStore: KeyStore {
    private let keys = OSAllocatedUnfairLock(initialState: [UUID: String]())

    public init() {}

    public func key(for account: UUID) throws -> String? {
        keys.withLock { $0[account] }
    }

    public func setKey(_ key: String, for account: UUID) throws {
        keys.withLock { $0[account] = key }
    }

    public func removeKey(for account: UUID) throws {
        keys.withLock { $0[account] = nil }
    }

    public func accounts() throws -> [UUID] {
        keys.withLock { Array($0.keys) }
    }
}
