import Foundation

public actor EngineRegistry {
    private let store: EngineSettingsStore
    private let keys: any KeyStore

    public init(store: EngineSettingsStore = EngineSettingsStore(), keys: any KeyStore = KeychainKeyStore()) {
        self.store = store
        self.keys = keys
    }

    public func settings() async throws -> EngineSettings {
        try await store.load()
    }

    @discardableResult
    public func add(_ engine: Engine, account: Account, key: String?) async throws -> EngineSettings {
        var settings = try await store.load()
        settings.add(engine, account: account)
        try await store.save(settings)
        if let key, !key.isEmpty {
            try keys.setKey(key, for: account.id)
        }
        return settings
    }

    @discardableResult
    public func remove(_ engine: Engine) async throws -> EngineSettings {
        var settings = try await store.load()
        let orphan = settings.remove(engine)
        try await store.save(settings)
        if let orphan {
            try keys.removeKey(for: orphan.id)
        }
        return settings
    }

    @discardableResult
    public func makeDefault(_ engine: Engine) async throws -> EngineSettings {
        var settings = try await store.load()
        settings.makeDefault(engine)
        try await store.save(settings)
        return settings
    }

    public func setKey(_ key: String, for account: Account) throws {
        try keys.setKey(key, for: account.id)
    }

    public func key(for account: Account) throws -> String? {
        try keys.key(for: account.id)
    }

    @discardableResult
    public func pruneOrphanKeys() async throws -> [UUID] {
        let known = Set(try await store.load().accounts.map(\.id))
        let orphans = try keys.accounts().filter { !known.contains($0) }
        for account in orphans {
            try keys.removeKey(for: account)
        }
        return orphans
    }
}
