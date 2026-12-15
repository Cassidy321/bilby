import Foundation
import os

public final class StubProtocol: URLProtocol {
    public typealias Handler = @Sendable (URLRequest) -> (status: Int, headers: [String: String], body: Data)?

    private static let handlers = OSAllocatedUnfairLock(initialState: [String: Handler]())
    private static let held = OSAllocatedUnfairLock(initialState: Set<String>())
    private static let seen = OSAllocatedUnfairLock(initialState: [String: [URLRequest]]())
    private static let stopped = OSAllocatedUnfairLock(initialState: [String: Int]())
    private static let failures = OSAllocatedUnfairLock(initialState: [String: NSError]())

    public static func register(host: String, _ handler: @escaping Handler) {
        handlers.withLock { $0[host] = handler }
    }

    public static func hold(host: String) {
        held.withLock { _ = $0.insert(host) }
    }

    public static func release(host: String) {
        held.withLock { _ = $0.remove(host) }
    }

    public static func fail(host: String, with error: NSError) {
        failures.withLock { $0[host] = error }
    }

    public static func requests(for host: String) -> [URLRequest] {
        seen.withLock { $0[host] ?? [] }
    }

    public static func fileName(in request: URLRequest) -> String? {
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var start = [UInt8](repeating: 0, count: 4_096)
        let count = stream.read(&start, maxLength: start.count)
        let head = String(decoding: start.prefix(max(0, count)), as: UTF8.self)
        return head.firstMatch(of: /filename="([^"]+)"/).map { String($0.output.1) }
    }

    public static func stops(for host: String) -> Int {
        stopped.withLock { $0[host] ?? 0 }
    }

    public static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override public class func canInit(with request: URLRequest) -> Bool { true }
    override public class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override public func startLoading() {
        let request = self.request
        Self.seen.withLock { $0[request.url?.host() ?? "", default: []].append(request) }
        answerOnceReleased()
    }

    @objc private func answerOnceReleased() {
        let host = request.url?.host() ?? ""
        guard Self.held.withLock({ $0.contains(host) }) else { return answer(request, from: host) }
        perform(#selector(answerOnceReleased), with: nil, afterDelay: 0.005)
    }

    private func answer(_ request: URLRequest, from host: String) {
        if let failure = Self.failures.withLock({ $0[host] }) {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        guard let handler = Self.handlers.withLock({ $0[host] }), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        guard let result = handler(request) else { return }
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

    override public func stopLoading() {
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        let host = request.url?.host() ?? ""
        Self.stopped.withLock { $0[host, default: 0] += 1 }
    }
}
