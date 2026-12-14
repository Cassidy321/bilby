import BilbyCore
import BilbyStorage
import Foundation
import Testing

@testable import BilbyEngines

struct EngineErrorTests {
    @Test func refusedKey() throws {
        let error = EngineError.classify(status: 401, body: try Fixture.data("mistral-401"), host: "api.mistral.ai")
        #expect(error.failure == .unauthorized)
        #expect(error.message == "Invalid API Key")
    }

    @Test func refusedParameterKeepsTheServerMessage() throws {
        let error = EngineError.classify(status: 400, body: try Fixture.data("mistral-words"), host: "api.mistral.ai")
        #expect(error.failure == .rejected)
        #expect(error.message == "Word-level segments are not enabled for this model")
    }

    @Test(arguments: [
        (403, TranscriptionFailure.unauthorized), (404, .rejected), (413, .tooLarge), (415, .rejected),
        (422, .rejected), (429, .rateLimited), (500, .server), (504, .server),
    ])
    func statusCodes(status: Int, failure: TranscriptionFailure) {
        #expect(EngineError.classify(status: status, body: Data(), host: "h").failure == failure)
    }

    @Test func rateLimitReadsRetryAfter() {
        let error = EngineError.classify(status: 429, body: Data(), host: "api.groq.com", retryAfter: "12")
        #expect(error.retryAfter == 12)
    }

    @Test func nestedOpenAIErrorMessage() {
        let body = Data(#"{"error":{"message":"Invalid file format.","type":"invalid_request_error"}}"#.utf8)
        #expect(EngineError.classify(status: 400, body: body, host: "h").message == "Invalid file format.")
    }

    @Test func plainTextBodyIsKeptShort() {
        let body = Data(String(repeating: "x", count: 1_000).utf8)
        #expect(EngineError.classify(status: 502, body: body, host: "h").message?.count == 300)
    }

    @Test(arguments: [
        (URLError.Code.notConnectedToInternet, TranscriptionFailure.offline), (.timedOut, .timedOut),
        (.cannotConnectToHost, .offline), (.appTransportSecurityRequiresSecureConnection, .rejected),
        (.serverCertificateUntrusted, .rejected), (.badURL, .rejected),
    ])
    func transportErrors(code: URLError.Code, failure: TranscriptionFailure) {
        #expect(EngineError.classify(URLError(code), host: "h", wasReached: true).failure == failure)
    }

    @Test func aServerThatNeverConnectedIsOfflineNotLate() {
        #expect(EngineError.classify(URLError(.timedOut), host: "h", wasReached: false).failure == .offline)
    }

    @Test func failuresOutsideTheEngineGetTheirOwnClass() {
        let id = UUID()
        #expect(TranscriptionFailure(TranscriberError.alreadyRunning(id)) == .alreadyRunning)
        #expect(TranscriptionFailure(TranscriberError.audioMissing(id)) == .audioUnreadable)
        #expect(TranscriptionFailure(AudioTranscoderError.noAudioTrack) == .audioUnreadable)
        #expect(TranscriptionFailure(CocoaError(.fileWriteOutOfSpace)) == .local)
        #expect(TranscriptionFailure(EngineError(failure: .server, host: "h", status: 502)) == .server)
    }
}
