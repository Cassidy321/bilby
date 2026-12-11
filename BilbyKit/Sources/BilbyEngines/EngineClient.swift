import BilbyCore
import Foundation

public struct EngineClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func transcribe(
        file: URL,
        with endpoint: Endpoint,
        workFolder: URL,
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
        request.timeoutInterval = 60 * 30
        request.setValue(MultipartBody.contentType(boundary: boundary), forHTTPHeaderField: "Content-Type")
        if let key = endpoint.key, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(
                for: request, fromFile: body, delegate: UploadProgress(onUpload))
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw EngineError.classify(error, host: host)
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
            decoded.text?.isEmpty == false || !decoded.segments.isEmpty
        else {
            throw EngineError(failure: .unreadable, host: host, status: http.statusCode)
        }
        return (decoded, data)
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate, Sendable {
    private let report: @Sendable (Int64, Int64) -> Void

    init(_ report: @escaping @Sendable (Int64, Int64) -> Void) {
        self.report = report
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        report(totalBytesSent, totalBytesExpectedToSend)
    }
}
