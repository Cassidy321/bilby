import BilbyCore
import Foundation

public struct EngineError: Error, Hashable, Sendable {
    public var failure: TranscriptionFailure
    public var host: String
    public var status: Int?
    public var message: String?
    public var retryAfter: TimeInterval?

    public static func classify(status: Int, body: Data, host: String, retryAfter: String? = nil) -> EngineError {
        let failure: TranscriptionFailure =
            switch status {
            case 401, 403: .unauthorized
            case 413: .tooLarge
            case 429: .rateLimited
            case 500...599: .server
            default: .rejected
            }
        return EngineError(
            failure: failure, host: host, status: status, message: serverMessage(in: body),
            retryAfter: retryAfter.flatMap(TimeInterval.init))
    }

    public static func classify(_ error: URLError, host: String, wasReached: Bool) -> EngineError {
        let failure: TranscriptionFailure =
            switch error.code {
            case .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed, .serverCertificateUntrusted,
                .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
                .clientCertificateRejected, .clientCertificateRequired, .badURL, .unsupportedURL:
                .rejected
            case .timedOut where wasReached: .timedOut
            default: .offline
            }
        return EngineError(failure: failure, host: host, message: error.localizedDescription)
    }

    static func serverMessage(in body: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            guard let text = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !text.isEmpty
            else { return nil }
            return String(text.prefix(300))
        }
        return ["message", "detail", "error"].lazy.compactMap { object[$0] as? String }.first
            ?? (object["error"] as? [String: Any])?["message"] as? String
    }
}
