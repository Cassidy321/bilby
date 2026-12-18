import BilbyCore
import BilbyStorage
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyAudio
@testable import BilbyUI

@MainActor
func wait(
    sourceLocation: SourceLocation = #_sourceLocation, for condition: () async throws -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(120)
    while clock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("The expected state never came", sourceLocation: sourceLocation)
}

func audio(_ name: String, seconds: Double = 1) throws -> URL {
    let url = TestAudio.temporaryURL(name)
    try TestAudio.tonesWithSilence(at: url, parts: [(seconds, true)])
    return url
}

final class Conversions: Sendable {
    private let held = OSAllocatedUnfairLock(initialState: Set<String>())

    func hold(_ fileName: String) {
        held.withLock { _ = $0.insert(fileName) }
    }

    func release() {
        held.withLock { $0.removeAll() }
    }

    var convert: AudioConversion {
        { source, destination, format, range, progress in
            while self.held.withLock({ $0.contains(source.lastPathComponent) }), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return try await AudioTranscoder.transcode(
                source, to: destination, format: format, range: range, progress: progress)
        }
    }
}

final class FakeNoticeCenter: NoticeCenter {
    private struct State {
        var permission = NoticePermission.notAsked
        var requests = 0
        var posted: [Notice] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var requests: Int { state.withLock { $0.requests } }
    var posted: [Notice] { state.withLock { $0.posted } }

    func set(_ permission: NoticePermission) {
        state.withLock { $0.permission = permission }
    }

    func permission() async -> NoticePermission {
        state.withLock { $0.permission }
    }

    func requestPermission() async {
        state.withLock {
            $0.requests += 1
            $0.permission = .allowed
        }
    }

    func post(_ notice: Notice) async {
        state.withLock { $0.posted.append(notice) }
    }
}

final class FakeAccess: Sendable {
    private struct State {
        var microphone: MicrophoneAccess
        var answer = MicrophoneAccess.granted
        var isHeld = false
        var questions: [String] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(_ microphone: MicrophoneAccess) {
        state = OSAllocatedUnfairLock(initialState: State(microphone: microphone))
    }

    var questions: [String] { state.withLock { $0.questions } }

    func hold() { state.withLock { $0.isHeld = true } }

    func release() { state.withLock { $0.isHeld = false } }

    func set(_ microphone: MicrophoneAccess) { state.withLock { $0.microphone = microphone } }

    func willAnswer(_ answer: MicrophoneAccess) { state.withLock { $0.answer = answer } }

    var access: RecordingAccess {
        RecordingAccess(
            microphone: { self.state.withLock { $0.microphone } },
            askForTheMicrophone: {
                await self.ask("microphone")
                return self.state.withLock { state in
                    if state.microphone == .notAsked { state.microphone = state.answer }
                    return state.microphone
                }
            },
            askForTheCallAudio: { await self.ask("call audio") })
    }

    private func ask(_ question: String) async {
        state.withLock { $0.questions.append(question) }
        while state.withLock({ $0.isHeld }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

extension CallStatus {
    static func recording(_ change: (inout CallStatus) -> Void = { _ in }) -> CallStatus {
        var status = CallStatus(
            meeting: UUID(), phase: .recording, duration: 1, bytesWritten: 0, microphone: .recording, isMuted: false,
            microphoneName: "Micro", microphoneLevel: 0, isInCall: false, callLevel: 0, alerts: [])
        change(&status)
        return status
    }
}

@MainActor
final class Frontmost {
    var isFrontmost = false
}

extension Notices {
    @MainActor
    static func fake(
        _ center: FakeNoticeCenter = FakeNoticeCenter(), frontmost: Frontmost = Frontmost()
    ) throws -> Notices {
        Notices(center: center, defaults: try Scratch.defaults()) { frontmost.isFrontmost }
    }
}

@MainActor
final class FakeDepartureHost: DepartureHost {
    private(set) var questions: [QuitQuestion] = []
    private(set) var dismissals = 0
    private(set) var hidings = 0
    private(set) var showings = 0
    private(set) var terminations = 0
    private(set) var finishedTerminations: [Bool] = []
    private var answer: (@MainActor (Departure.Answer) -> Void)?

    func ask(_ question: QuitQuestion, answer: @escaping @MainActor (Departure.Answer) -> Void) {
        questions.append(question)
        self.answer = answer
    }

    func reply(_ answer: Departure.Answer) {
        self.answer?(answer)
        self.answer = nil
    }

    func dismissQuestion() {
        dismissals += 1
        answer?(.stay)
        answer = nil
    }

    func hide() {
        hidings += 1
    }

    func show() {
        showings += 1
    }

    func finishTerminating(_ quits: Bool) {
        finishedTerminations.append(quits)
    }

    func terminate() {
        terminations += 1
    }
}
