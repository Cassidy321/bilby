import Foundation
import os

@testable import BilbyEngines

enum Fixture {
    static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}

final class StubProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (status: Int, headers: [String: String], body: Data)

    private static let handlers = OSAllocatedUnfairLock(initialState: [String: Handler]())
    private static let seen = OSAllocatedUnfairLock(initialState: [String: [URLRequest]]())

    static func register(host: String, _ handler: @escaping Handler) {
        handlers.withLock { $0[host] = handler }
    }

    static func requests(for host: String) -> [URLRequest] {
        seen.withLock { $0[host] ?? [] }
    }

    static func respond(host: String, status: Int = 200, fixture: String) {
        register(host: host) { _ in (status, [:], (try? Fixture.data(fixture)) ?? Data()) }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let host = request.url?.host() ?? ""
        Self.seen.withLock { $0[host, default: []].append(request) }
        guard let handler = Self.handlers.withLock({ $0[host] }), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let result = handler(request)
        let response = HTTPURLResponse(
            url: url, statusCode: result.status, httpVersion: "HTTP/1.1", headerFields: result.headers)
        if let response, (300..<400).contains(result.status), let location = result.headers["Location"],
            let target = URL(string: location)
        {
            var redirected = request
            redirected.url = target
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: result.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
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
