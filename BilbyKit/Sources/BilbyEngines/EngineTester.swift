import BilbyCore
import Foundation

public struct EngineTestResult: Codable, Hashable, Sendable {
    public enum Outcome: Codable, Hashable, Sendable {
        case answered(timing: Timing, speakers: Bool)
        case failed(TranscriptionFailure, status: Int?)
    }

    public var date: Date
    public var host: String
    public var outcome: Outcome

    public init(date: Date = .now, host: String, outcome: Outcome) {
        self.date = date
        self.host = host
        self.outcome = outcome
    }
}

public struct EngineTester: Sendable {
    public static let timeout: TimeInterval = 30

    private let client: EngineClient
    private let workFolder: URL

    public init(client: EngineClient = EngineClient(), workFolder: URL = .temporaryDirectory) {
        self.client = client
        self.workFolder = workFolder
    }

    public func test(_ endpoint: Endpoint, sample: URL) async throws -> EngineTestResult {
        let host = endpoint.account.host
        do {
            let (response, _) = try await client.transcribe(
                file: sample, with: endpoint, workFolder: workFolder, timeout: Self.timeout)
            let speakers = response.segments.contains { $0.speaker != nil }
            return EngineTestResult(host: host, outcome: .answered(timing: response.timing, speakers: speakers))
        } catch let error as EngineError {
            return EngineTestResult(host: host, outcome: .failed(error.failure, status: error.status))
        }
    }
}
