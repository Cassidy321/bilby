import BilbyTestSupport
import Foundation

@testable import BilbyEngines

enum Fixture {
    static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}

extension StubProtocol {
    static func respond(host: String, status: Int = 200, fixture: String) {
        register(host: host) { _ in (status, [:], (try? Fixture.data(fixture)) ?? Data()) }
    }
}

struct StubbedEngine {
    let host = "\(UUID().uuidString.lowercased()).test"
    let client = EngineClient(session: StubProtocol.session())

    var account: Account {
        Account(name: "Test", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
    }

    func endpoint(
        model: String = "voxtral-mini-transcribe-3", parameters: [Parameter] = [], uploadLimit: Int? = nil,
        key: String? = "k"
    ) -> Endpoint {
        let account = account
        let engine = Engine(
            name: "Test engine", accountID: account.id, model: model, parameters: parameters, uploadLimit: uploadLimit)
        return Endpoint(engine: engine, account: account, key: key)
    }
}
