import BilbyCore
import Foundation
import Testing

@testable import BilbyAudio
@testable import BilbyUI

@MainActor
struct RecordingAlertTests {
    private static let start = Date(timeIntervalSince1970: 1_797_000_000)
    private static let lowDisk = CallAlert.lowDisk(available: 940_000_000, recordingLeft: 3_100)

    private let recording = OngoingRecording(startedAt: start)

    private static func status(
        _ alerts: [CallAlert], at duration: TimeInterval = 600, isInCall: Bool = true, callLevel: Float? = 0,
        microphone: MicrophoneState = .recording
    ) -> CallStatus {
        .recording {
            $0.duration = duration
            $0.microphone = microphone
            $0.microphoneName = "MacBook"
            $0.isInCall = isInCall
            $0.callLevel = callLevel
            $0.alerts = alerts
        }
    }

    private static func change(
        at time: TimeInterval = 540, interruption: TimeInterval = 5, from: String? = "AirPods", to: String? = "MacBook"
    ) -> CallAlert {
        .microphoneChanged(at: time, interruption: interruption, from: from, to: to)
    }

    private func shown(_ status: CallStatus) -> RecordingAlert.Kind? {
        recording.show(status)
        return recording.alert?.kind
    }

    @Test func theWorstAlertIsShownFirst() {
        var alerts: [CallAlert] = [
            Self.change(), Self.lowDisk, .heardNothingFromTheCall, .microphoneLost(since: 590),
        ]
        var seen: [RecordingAlert.Kind?] = []
        while !alerts.isEmpty {
            seen.append(shown(Self.status(alerts)))
            alerts.removeLast()
        }
        #expect(seen == [.voiceLost, .nothingHeard, .lowDisk, .microphoneChanged])
        #expect(shown(Self.status([])) == nil)
    }

    @Test func nothingHeardClearsAtTheFirstSound() {
        #expect(shown(Self.status([.heardNothingFromTheCall])) == .nothingHeard)
        #expect(recording.hasHeardNothing)

        #expect(shown(Self.status([], callLevel: 0.1)) == nil)
        #expect(!recording.hasHeardNothing)
    }

    @Test func theCallSaysItWasNotHeardEvenBehindAWorseAlert() {
        #expect(shown(Self.status([.heardNothingFromTheCall, .microphoneLost(since: 590)])) == .voiceLost)
        #expect(recording.hasHeardNothing)
    }

    @Test func theSpeakersAreNotAnAlert() {
        #expect(shown(Self.status([.builtInSpeakers])) == nil)
        #expect(shown(Self.status([.builtInSpeakers, Self.change()])) == .microphoneChanged)
    }

    @Test func aChangeOfMicrophoneFadesAMinuteAfterTheVoiceIsBack() {
        let change = Self.change(at: 100, interruption: 400)
        #expect(shown(Self.status([change], at: 501)) == .microphoneChanged)
        #expect(shown(Self.status([change], at: 559)) == .microphoneChanged)
        #expect(shown(Self.status([change], at: 560)) == nil)
        #expect(recording.voice == .heard(microphone: "MacBook", since: Self.start.addingTimeInterval(500)))
    }

    @Test func aChangeOfMicrophoneGivesTheSameTimeEverywhere() throws {
        recording.show(Self.status([Self.change(at: 100, interruption: 400)], at: 501, isInCall: false))

        let back = Wording.clock(Self.start.addingTimeInterval(500))
        let alert = try #require(recording.alert)
        #expect(RecordingText.title(of: alert) == localized("Microphone changed at \(back)"))
        #expect(
            RecordingText.voice(in: recording).source
                == localized("\("MacBook") since \(back)"))
    }

    @Test func nothingIsCalledBackWhileTheMicrophoneIsGoneAgain() {
        #expect(shown(Self.status([Self.change(at: 60)], at: 100, microphone: .interrupted(since: 90))) == nil)
        #expect(shown(Self.status([Self.change(at: 60)], at: 100)) == .microphoneChanged)
    }

    @Test func aChangeHiddenByTheMuteDoesNotGiveItsTimeToTheNextMicrophone() {
        var status = Self.status([Self.change(at: 540)], at: 560)
        status.microphoneName = "USB"
        #expect(shown(status) == nil)
        #expect(recording.voice == .heard(microphone: "USB", since: nil))
    }

    @Test func aMicrophoneThatNeverRecordedWasNotCutOff() {
        #expect(shown(Self.status([Self.change(at: 0, interruption: 80, from: nil)], at: 90)) == nil)
    }

    @Test(arguments: ["MacBook", nil])
    func theSameOrAnUnknownMicrophoneIsNeverCalledChanged(to: String?) throws {
        recording.show(Self.status([Self.change(from: "MacBook", to: to)]))

        let alert = try #require(recording.alert)
        let cut = Wording.clock(Self.start.addingTimeInterval(540))
        #expect(RecordingText.title(of: alert) == localized("Microphone interrupted at \(cut)"))
        #expect(recording.voice == .heard(microphone: "MacBook", since: nil))
    }

    private static let callIsRecorded = localized("The call is still being recorded.")
    private static let macAudioIsRecorded = localized("The Mac audio is still being recorded.")

    private func reassurance(heard: Float?, now level: Float?, isInCall: Bool = true) throws -> String? {
        recording.show(Self.status([], isInCall: isInCall, callLevel: heard))
        let lost = [CallAlert.microphoneLost(since: 590)]
        recording.show(
            Self.status(lost, isInCall: isInCall, callLevel: level, microphone: .lost(since: 590)))
        let alert = try #require(recording.alert)
        let explanation = RecordingText.explanation(of: alert, in: recording)
        let notice = try #require(RecordingText.notice(of: alert, in: recording))
        return [Self.callIsRecorded, Self.macAudioIsRecorded].first {
            #expect(explanation.contains($0) == notice.contains($0))
            return explanation.contains($0)
        }
    }

    @Test func aLostVoiceOnlyReassuresAboutACallThatWasHeard() throws {
        #expect(try reassurance(heard: 0, now: 0) == nil)
        #expect(try reassurance(heard: 0.1, now: nil) == nil)
        #expect(try reassurance(heard: 0.1, now: 0) == Self.callIsRecorded)
        #expect(try reassurance(heard: 0.1, now: 0, isInCall: false) == Self.macAudioIsRecorded)
    }

    private func lostVoiceTexts(since: TimeInterval) throws -> [String?] {
        recording.show(Self.status([.microphoneLost(since: since)], microphone: .lost(since: since)))
        let alert = try #require(recording.alert)
        return [
            RecordingText.title(of: alert), RecordingText.explanation(of: alert, in: recording),
            RecordingText.short(alert), RecordingText.notice(of: alert, in: recording),
            RecordingText.voice(in: recording).source,
        ]
    }

    private static let fromTheStart =
        localized("Your voice hasn’t been recorded since the start") + ". "
        + localized("Connect a microphone or a headset, and Bilby records your voice right away.")

    private static func lostAt(_ clock: String, then middle: String? = nil) -> String {
        [
            localized("Your voice hasn’t been recorded since \(clock)") + ".", middle,
            localized("Connect a microphone or a headset, and your voice comes back by itself."),
        ].compactMap { $0 }.joined(separator: " ")
    }

    @Test func aMicrophoneMissingFromTheStartWasNeverLost() throws {
        #expect(
            try lostVoiceTexts(since: 0) == [
                localized("Your voice hasn’t been recorded since the start"),
                Self.fromTheStart,
                localized("Your voice isn’t recorded"),
                localized("Your voice isn’t recorded: no microphone."),
                Self.fromTheStart,
            ])

        let clock = Wording.clock(Self.start.addingTimeInterval(590))
        #expect(
            try lostVoiceTexts(since: 590) == [
                localized("Your voice hasn’t been recorded since \(clock)"),
                Self.lostAt(clock),
                localized("Your voice isn’t being recorded"),
                localized("Your voice isn’t being recorded anymore."),
                Self.lostAt(clock),
            ])
    }

    @Test func bothSidesMissingAreSaidTogether() throws {
        recording.show(
            Self.status([.heardNothingFromTheCall, .microphoneLost(since: 590)], microphone: .lost(since: 590)))
        let explanation = RecordingText.explanation(of: try #require(recording.alert), in: recording)
        #expect(explanation.contains(localized("Nothing heard from the call either.")))
        #expect(!explanation.contains(Self.callIsRecorded))
    }

    @Test func theLegendSaysWhatBecomesOfTheCallWhenTheVoiceIsLost() {
        let clock = Wording.clock(Self.start.addingTimeInterval(590))
        let lost = [CallAlert.microphoneLost(since: 590)]
        func legend(_ alerts: [CallAlert], callLevel: Float?, isInCall: Bool = true) -> String {
            recording.show(
                Self.status(alerts, isInCall: isInCall, callLevel: callLevel, microphone: .lost(since: 590)))
            return RecordingText.voice(in: recording).source
        }

        #expect(legend(lost, callLevel: 0) == Self.lostAt(clock))
        #expect(
            legend(lost + [.heardNothingFromTheCall], callLevel: 0)
                == Self.lostAt(
                    clock, then: localized("Nothing heard from the call either.")))
        #expect(legend(lost, callLevel: 0.1) == Self.lostAt(clock, then: Self.callIsRecorded))
        #expect(legend(lost, callLevel: 0.1, isInCall: false) == Self.lostAt(clock, then: Self.macAudioIsRecorded))
        #expect(RecordingText.voice(in: recording).name == localized("No microphone"))
    }

    @Test func aLostVoiceLeavesTheCardToTheNextAlert() {
        let lost = CallAlert.microphoneLost(since: 590)
        let cards: [RecordingAlert.Kind?] = [
            [lost], [lost, Self.lowDisk], [lost, .heardNothingFromTheCall, Self.lowDisk], [Self.lowDisk],
        ].map { alerts in
            recording.show(Self.status(alerts, microphone: .lost(since: 590)))
            #expect(recording.alert?.kind == .voiceLost || !alerts.contains(lost))
            return recording.cardAlert?.kind
        }

        #expect(cards == [nil, .lowDisk, .nothingHeard, .lowDisk])
    }

    nonisolated private static let timesLeft: [(minutes: Int, shown: Double)] = [
        (51, 50), (61, 60), (90, 90), (9, 9), (0, 1),
    ]

    @Test(arguments: timesLeft)
    func theTimeLeftIsRoundedDown(minutes: Int, shown: Double) {
        #expect(RecordingText.timeLeft(minutes) == Wording.audioLength(shown * 60))
    }

    @Test func stoppingHidesTheAlert() {
        recording.show(Self.status([Self.lowDisk]))
        recording.stop(.lowDisk)
        #expect(recording.alert == nil)
        #expect(recording.alerts.isEmpty)
        #expect(RecordingText.state(of: recording) == localized("Recording stopped: not enough space"))
    }

    @Test func theAlertsAboutTheVoiceStayQuietWhileItIsMuted() {
        #expect(shown(Self.status([Self.change()])) == .microphoneChanged)

        recording.mute()
        #expect(recording.alerts.isEmpty)
        #expect(shown(Self.status([Self.change(), .microphoneLost(since: 590)])) == nil)
        #expect(shown(Self.status([Self.change(), Self.lowDisk])) == .lowDisk)
        #expect(shown(Self.status([Self.change(), Self.lowDisk, .heardNothingFromTheCall])) == .nothingHeard)

        recording.unmute()
        #expect(shown(Self.status([Self.change()])) == .microphoneChanged)
    }

    @Test func aMutedVoiceOnlyReassuresAboutACallThatWasHeard() {
        let clock = Wording.clock(Self.start.addingTimeInterval(600))
        let source = {
            RecordingText.voice(in: recording).source
        }
        recording.show(Self.status([], callLevel: 0))
        recording.mute()
        #expect(source() == localized("Since \(clock)"))
        #expect(RecordingText.muted(in: recording) == localized("Your voice is muted"))

        recording.show(Self.status([], callLevel: 0.1))
        #expect(source() == localized("Since \(clock). The call is still being recorded."))
        #expect(
            RecordingText.muted(in: recording)
                == localized("Your voice is muted. The call is still being recorded."))

        recording.show(Self.status([], isInCall: false, callLevel: 0.1))
        #expect(source() == localized("Since \(clock). Mac audio is still being recorded."))
    }

    @Test func anEpisodeIsToldOnce() {
        var episodes = AlertEpisodes()
        let lost = RecordingAlert.voiceLost(since: Self.start)
        let low = { RecordingAlert.lowDisk(available: $0, minutesLeft: 0) }

        #expect(episodes.starting(in: [lost], at: 10) == [lost])
        #expect(episodes.starting(in: [lost, low(900)], at: 11) == [low(900)])
        for time in 12...2_000 {
            #expect(episodes.starting(in: [lost, low(900 - Int64(time))], at: TimeInterval(time)).isEmpty)
        }
    }

    @Test func anAlertThatComesAndGoesIsNotRepeatedButOneThatStaysIs() {
        var episodes = AlertEpisodes()
        let lost = RecordingAlert.voiceLost(since: Self.start)

        #expect(episodes.starting(in: [lost], at: 10) == [lost])
        #expect(episodes.starting(in: [], at: 20).isEmpty)
        #expect(episodes.starting(in: [lost], at: 30).isEmpty)
        #expect(episodes.starting(in: [lost], at: 69).isEmpty)
        #expect(episodes.starting(in: [lost], at: 70) == [lost])
        #expect(episodes.starting(in: [lost], at: 71).isEmpty)
        #expect(episodes.starting(in: [], at: 72).isEmpty)
        #expect(episodes.starting(in: [lost], at: 500) == [lost])
    }

    @Test func freeSpaceThatWaversIsToldAtMostEveryTenMinutes() {
        var episodes = AlertEpisodes()
        let low = RecordingAlert.lowDisk(available: 900, minutesLeft: 0)
        let told = (0..<1_200).filter { second in
            !episodes.starting(in: second.isMultiple(of: 2) ? [low] : [], at: TimeInterval(second)).isEmpty
        }
        #expect(told == [0, 600])
    }
}
