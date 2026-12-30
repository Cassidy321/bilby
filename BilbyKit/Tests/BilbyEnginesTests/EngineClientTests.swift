import BilbyCore
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyEngines

@Suite(.scratch)
struct EngineClientTests {
    private let stub = StubbedEngine()
    private let folder = Scratch.folder.appending(path: "client")

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func audioFile() throws -> URL {
        let url = folder.appending(path: "upload.m4a")
        try Data("fake audio".utf8).write(to: url)
        return url
    }

    @Test func sendsTheEngineWithTheKeyAndCleansUp() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")

        let result = try await stub.client.transcribe(
            file: try audioFile(), with: stub.endpoint(key: "sk-secret"), workFolder: folder)

        let request = try #require(StubProtocol.requests(for: stub.host).first)
        #expect(request.url?.absoluteString == "https://\(stub.host)/v1/audio/transcriptions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-secret")
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        #expect(result.response.segments.count == 15)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["upload.m4a"])
    }

    @Test func noKeyMeansNoAuthorizationHeader() async throws {
        StubProtocol.register(host: stub.host) { _ in (200, [:], Data(#"{"text":"Salut"}"#.utf8)) }

        _ = try await stub.client.transcribe(file: try audioFile(), with: stub.endpoint(key: nil), workFolder: folder)

        #expect(StubProtocol.requests(for: stub.host).first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func httpErrorsAreClassified() async throws {
        StubProtocol.respond(host: stub.host, status: 401, fixture: "mistral-401")

        await #expect(
            throws: EngineError(failure: .unauthorized, host: stub.host, status: 401, message: "Invalid API Key")
        ) {
            _ = try await stub.client.transcribe(file: try audioFile(), with: stub.endpoint(), workFolder: folder)
        }
    }

    @Test func anEmptyAnswerIsUnreadable() async throws {
        StubProtocol.register(host: stub.host) { _ in (200, [:], Data("{}".utf8)) }

        await #expect(throws: EngineError(failure: .unreadable, host: stub.host, status: 200)) {
            _ = try await stub.client.transcribe(file: try audioFile(), with: stub.endpoint(), workFolder: folder)
        }
    }

    @Test func aKeyIsNeverSentInClearToAnotherMachine() async throws {
        let lan = Account(
            name: "Serveur maison", baseURL: URL(string: "http://192.168.1.40:8000/v1") ?? URL(filePath: "/"))
        let engine = Engine(name: "Local", accountID: lan.id, model: "whisper")

        await #expect(throws: EngineError.self) {
            _ = try await stub.client.transcribe(
                file: try audioFile(), with: Endpoint(engine: engine, account: lan, key: "sk-secret"),
                workFolder: folder)
        }
        #expect(StubProtocol.requests(for: "192.168.1.40").isEmpty)
    }

    @Test func aKeyMayGoToThisMacOverHTTP() {
        #expect(EngineClient.mayCarryKey(URL(string: "http://localhost:8000/v1") ?? URL(filePath: "/")))
        #expect(EngineClient.mayCarryKey(URL(string: "http://127.0.0.1:8000/v1") ?? URL(filePath: "/")))
        #expect(EngineClient.mayCarryKey(URL(string: "https://api.mistral.ai/v1") ?? URL(filePath: "/")))
        #expect(!EngineClient.mayCarryKey(URL(string: "http://192.168.1.40:8000/v1") ?? URL(filePath: "/")))
    }

    @Test func nothingAboutAServiceIsKept() {
        let configuration = EngineClient.privateSession.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
    }

    @Test(arguments: [
        ("https://api.example.com/v1", "https://api.example.com/v1"),
        (" http://192.168.1.40:8000/v1\n", "http://192.168.1.40:8000/v1"),
        ("HTTPS://api.example.com", "HTTPS://api.example.com"),
    ])
    func aFullAddressIsUsable(text: String, expected: String) {
        #expect(EngineAddress(text).url?.absoluteString == expected)
    }

    @Test(arguments: ["", "api.example.com/v1", "ftp://api.example.com", "https://", "file:///v1"])
    func anAddressWithoutAServerIsIncomplete(text: String) {
        #expect(EngineAddress(text) == .incomplete)
    }

    @Test(arguments: [
        "https://name:secret@api.example.com/v1", "http://name@192.168.1.40:8000/v1",
        "https://:secret@api.example.com/v1",
    ])
    func anAddressWithAPasswordIsRefused(text: String) {
        #expect(EngineAddress(text) == .holdsPassword)
        #expect(EngineAddress(text).url == nil)
    }

    @Test func aRedirectToAnotherHostIsNotFollowed() async throws {
        let elsewhere = "\(UUID().uuidString.lowercased()).test"
        StubProtocol.register(host: stub.host) { _ in
            (302, ["Location": "https://\(elsewhere)/v1/audio/transcriptions"], Data())
        }
        StubProtocol.respond(host: elsewhere, fixture: "mistral-diarize")

        await #expect(throws: EngineError.self) {
            _ = try await stub.client.transcribe(
                file: try audioFile(), with: stub.endpoint(key: "sk-secret"), workFolder: folder)
        }
        #expect(StubProtocol.requests(for: elsewhere).isEmpty)
    }

    @Test func multipartBodyStreamsTheFileAndRepeatsArrayParameters() throws {
        let body = folder.appending(path: "body")
        try MultipartBody.write(
            fields: [
                Parameter("model", "whisper-large-v3-turbo"), Parameter("timestamp_granularities[]", "segment"),
                Parameter("timestamp_granularities[]", "word"),
            ],
            file: try audioFile(), mimeType: "audio/mp4", boundary: "B", to: body)

        let text = try String(contentsOf: body, encoding: .utf8)

        #expect(text.components(separatedBy: "name=\"timestamp_granularities[]\"").count == 3)
        #expect(text.contains("filename=\"upload.m4a\"\r\nContent-Type: audio/mp4\r\n\r\nfake audio\r\n"))
        #expect(text.hasSuffix("--B--\r\n"))
    }

    @Test func chunkPlanning() {
        #expect(ChunkPlanner.targetCuts(duration: 3120, size: 12_400_000, limit: nil).isEmpty)
        #expect(ChunkPlanner.targetCuts(duration: 3120, size: 12_400_000, limit: 25_000_000).isEmpty)
        #expect(ChunkPlanner.targetCuts(duration: 7800, size: 31_200_000, limit: 25_000_000) == [3900])
        #expect(ChunkPlanner.ranges(duration: 10, cuts: [6, 3]) == [0...3, 3...6, 6...10])
    }

    @Test func aConnectionThatFailsBelowHTTPIsOfflineNotALocalProblem() async throws {
        StubProtocol.fail(host: stub.host, with: NSError(domain: kCFErrorDomainCFNetwork as String, code: 310))

        let error = await #expect(throws: EngineError.self) {
            _ = try await stub.client.transcribe(file: try audioFile(), with: stub.endpoint(), workFolder: folder)
        }
        #expect(error?.failure == .offline)
    }
}
