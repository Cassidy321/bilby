import Foundation

public struct Preset: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var baseURL: URL
    public var needsKey: Bool
    public var keyPage: URL?
    public var models: [String]
    public var names: [String: String]?
    public var parameters: [Parameter]
    public var uploadLimit: Int?

    public static func bundled() throws -> [Preset] {
        guard let url = Bundle.module.url(forResource: "Presets", withExtension: "json") else { return [] }
        return try JSONDecoder().decode([Preset].self, from: Data(contentsOf: url))
    }

    public static func matching(_ account: Account, in presets: [Preset]) -> Preset? {
        presets.first { $0.baseURL.host() == account.baseURL.host() && $0.baseURL.port == account.baseURL.port }
    }

    public func name(for model: String) -> String {
        names?[model] ?? model
    }

    public func makeEngine(name: String? = nil, model: String? = nil, account: Account) -> Engine {
        let chosen = model ?? models.first ?? ""
        return Engine(
            name: name ?? self.name(for: chosen),
            accountID: account.id,
            model: chosen,
            parameters: parameters,
            uploadLimit: uploadLimit
        )
    }

    public func makeAccount() -> Account {
        Account(name: name, baseURL: baseURL)
    }
}
