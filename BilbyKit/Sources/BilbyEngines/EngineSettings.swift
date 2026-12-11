import Foundation

public struct Account: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public let baseURL: URL

    public init(id: UUID = UUID(), name: String, baseURL: URL) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
    }

    public var host: String {
        baseURL.host() ?? baseURL.absoluteString
    }

    public func serves(_ url: URL) -> Bool {
        Self.normalized(baseURL) == Self.normalized(url)
    }

    static func normalized(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : 0)
        var path = url.path()
        while path.hasSuffix("/") { path.removeLast() }
        return "\(scheme)://\(host):\(port)\(path)"
    }
}

public struct Parameter: Codable, Hashable, Sendable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

public struct Engine: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var accountID: UUID
    public var model: String
    public var parameters: [Parameter]
    public var uploadLimit: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        accountID: UUID,
        model: String,
        parameters: [Parameter] = [],
        uploadLimit: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.accountID = accountID
        self.model = model
        self.parameters = parameters
        self.uploadLimit = uploadLimit
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case accountID = "accountId"
        case model
        case parameters
        case uploadLimit
    }
}

public struct EngineSettings: Codable, Hashable, Sendable {
    public static let currentFormatVersion = 1

    public let formatVersion: Int
    public var accounts: [Account]
    public var engines: [Engine]
    public var defaultEngineID: UUID?

    public init(accounts: [Account] = [], engines: [Engine] = [], defaultEngineID: UUID? = nil) {
        self.formatVersion = Self.currentFormatVersion
        self.accounts = accounts
        self.engines = engines
        self.defaultEngineID = defaultEngineID
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion
        case accounts
        case engines
        case defaultEngineID = "defaultEngineId"
    }

    public var isReadOnly: Bool {
        formatVersion > Self.currentFormatVersion
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentFormatVersion, forKey: .formatVersion)
        try container.encode(accounts, forKey: .accounts)
        try container.encode(engines, forKey: .engines)
        try container.encodeIfPresent(defaultEngineID, forKey: .defaultEngineID)
    }

    public var defaultEngine: Engine? {
        engines.first { $0.id == defaultEngineID }
    }

    public func account(for engine: Engine) -> Account? {
        accounts.first { $0.id == engine.accountID }
    }

    public func engines(using account: Account) -> [Engine] {
        engines.filter { $0.accountID == account.id }
    }

    public mutating func add(_ engine: Engine, account: Account) {
        if !accounts.contains(where: { $0.id == account.id }) {
            accounts.append(account)
        }
        engines.append(engine)
        if defaultEngineID == nil {
            defaultEngineID = engine.id
        }
    }

    public mutating func update(_ engine: Engine) {
        guard let index = engines.firstIndex(where: { $0.id == engine.id }) else { return }
        engines[index] = engine
    }

    public mutating func makeDefault(_ engine: Engine) {
        guard engines.contains(where: { $0.id == engine.id }) else { return }
        defaultEngineID = engine.id
    }

    @discardableResult
    public mutating func remove(_ engine: Engine) -> Account? {
        engines.removeAll { $0.id == engine.id }
        if defaultEngineID == engine.id {
            defaultEngineID = engines.first?.id
        }
        guard !engines.contains(where: { $0.accountID == engine.accountID }),
            let index = accounts.firstIndex(where: { $0.id == engine.accountID })
        else { return nil }
        return accounts.remove(at: index)
    }
}
