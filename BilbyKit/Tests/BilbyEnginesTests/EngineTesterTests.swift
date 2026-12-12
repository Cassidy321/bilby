import AVFoundation
import BilbyCore
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyEngines

@Suite(.serialized, .timeLimit(.minutes(1)))
struct EngineTesterTests {
    private let stub = StubbedEngine()
    private let folder = FileManager.default.temporaryDirectory.appending(path: "bilby-tester-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var tester: EngineTester { EngineTester(client: stub.client, workFolder: folder) }

    private func sample() throws -> URL {
        let url = folder.appending(path: "sample.m4a")
        try Data("fake audio".utf8).write(to: url)
        return url
    }

    @Test func diarizedSegmentsAnswerWithTimesAndVoices() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-diarize")

        let result = try await tester.test(stub.endpoint(), sample: try sample())

        #expect(result.outcome == .answered(timing: .segment, speakers: true))
        #expect(result.host == stub.host)
    }

    @Test func wordTimesWithoutVoicesAreReported() async throws {
        StubProtocol.respond(host: stub.host, fixture: "groq-verbose")

        let result = try await tester.test(stub.endpoint(), sample: try sample())

        #expect(result.outcome == .answered(timing: .word, speakers: false))
    }

    @Test func plainTextAnswersWithoutTimes() async throws {
        StubProtocol.respond(host: stub.host, fixture: "mistral-plain")

        let result = try await tester.test(stub.endpoint(), sample: try sample())

        #expect(result.outcome == .answered(timing: .none, speakers: false))
    }

    @Test func aRefusedKeyIsAFailureNotAnError() async throws {
        StubProtocol.register(host: stub.host) { _ in (401, [:], Data(#"{"message":"Unauthorized"}"#.utf8)) }

        let result = try await tester.test(stub.endpoint(), sample: try sample())

        #expect(result.outcome == .failed(.unauthorized, status: 401))
    }

    @Test(.enabled(if: !AVSpeechSynthesisVoice.speechVoices().isEmpty))
    func theSpeechSampleAppearsOnlyOnceComplete() async throws {
        let url = folder.appending(path: "speech.m4a")
        let writing = Task {
            try await SpeechSample.write("Hello, this is a Bilby test.", language: "en-US", to: url)
        }
        let deadline = Date.now.addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: url.path), Date.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }

        let file = try AVAudioFile(forReading: url)

        #expect(file.length > 0)
        try await writing.value
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["speech.m4a"])
    }

    @Test(.enabled(if: !AVSpeechSynthesisVoice.speechVoices().isEmpty))
    func theSpeechSampleIsAShortVoice() async throws {
        let url = folder.appending(path: "speech.m4a")

        try await SpeechSample.write("Hello, this is a Bilby test.", language: "en-US", to: url)

        let file = try AVAudioFile(forReading: url)
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        #expect((1...6).contains(seconds))
        #expect(file.fileFormat.channelCount == 1)
    }
}
