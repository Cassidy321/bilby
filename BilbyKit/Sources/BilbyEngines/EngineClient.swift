import BilbyCore
import Foundation
import os

public struct EngineClient: Sendable {
    static let privateSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    private let session: URLSession

    public init() {
        self.init(session: Self.privateSession)
    }

    public init(session: URLSession) {
        self.session = session
    }

    public static func mayCarryKey(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" || ["localhost", "127.0.0.1", "::1"].contains(url.host()?.lowercased())
    }

    public func transcribe(
        file: URL,
        with endpoint: Endpoint,
        workFolder: URL,
        timeout: TimeInterval = 60 * 30,
        acceptsSilence: Bool = false,
        onUpload: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
    ) async throws -> (response: TranscriptionResponse, body: Data) {
        let host = endpoint.account.host
        let boundary = "bilby-\(UUID().uuidString)"
        let body = workFolder.appending(path: "request-\(UUID().uuidString).multipart")
        defer { try? FileManager.default.removeItem(at: body) }
        try MultipartBody.write(
            fields: [Parameter("model", endpoint.engine.model)] + endpoint.engine.parameters,
            file: file, mimeType: "audio/mp4", boundary: boundary, to: body)

        var request = URLRequest(url: endpoint.account.baseURL.appending(path: "audio/transcriptions"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(MultipartBody.contentType(boundary: boundary), forHTTPHeaderField: "Content-Type")
        if let key = endpoint.key, !key.isEmpty {
            guard Self.mayCarryKey(endpoint.account.baseURL) else {
                throw EngineError(
                    failure: .rejected, host: host, message: "An API key is only sent over HTTPS or to this Mac.")
            }
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        let delegate = TaskDelegate(onUpload)
        do {
            (data, response) = try await session.upload(for: request, fromFile: body, delegate: delegate)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw EngineError.classify(error, host: host, wasReached: delegate.hasSentData)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw EngineError(failure: .offline, host: host, message: error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw EngineError(failure: .unreadable, host: host)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw EngineError.classify(
                status: http.statusCode, body: data, host: host,
                retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        }
        guard let decoded = try? JSONDecoder().decode(TranscriptionResponse.self, from: data),
            decoded.text?.isEmpty == false || !decoded.segments.isEmpty || (acceptsSilence && decoded.isTranscript)
        else {
            throw EngineError(failure: .unreadable, host: host, status: http.statusCode)
        }
        return (decoded, data)
    }
}

private final class TaskDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let report: @Sendable (Int64, Int64) -> Void
    private let sent = OSAllocatedUnfairLock(initialState: false)

    var hasSentData: Bool { sent.withLock { $0 } }

    init(_ report: @escaping @Sendable (Int64, Int64) -> Void) {
        self.report = report
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        sent.withLock { $0 = true }
        report(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let from = task.originalRequest?.url, let to = request.url,
            from.scheme == to.scheme, from.host() == to.host(), from.port == to.port
        else { return nil }
        return request
    }
}
