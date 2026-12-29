import AppKit
import BilbyCore
import BilbyEngines
import BilbyTestSupport
import Foundation
import SwiftUI
import Testing
import os

@testable import BilbyStorage
@testable import BilbyUI

@MainActor
private final class FakePlayer: AudioPlayback {
    enum Call: Equatable {
        case load(String)
        case play(TimeInterval, Double)
        case rate(Double)
        case gain(Double)
        case pause
        case unload
    }

    var position: TimeInterval = 0
    var ticked: ((TimeInterval) -> Void)?
    var stopped: ((AudioStop) -> Void)?
    var isHeld = false
    var failure: (any Error)?
    var duration: TimeInterval = 0
    private(set) var calls: [Call] = []

    var plays: [Call] { calls.filter { if case .play = $0 { true } else { false } } }
    private(set) var isSounding = false

    func load(_ file: URL) async throws -> TimeInterval {
        calls.append(.load(file.deletingLastPathComponent().lastPathComponent))
        while isHeld, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        try Task.checkCancellation()
        if let failure { throw failure }
        return duration
    }

    func play(from start: TimeInterval, at rate: Double) {
        position = start
        isSounding = true
        calls.append(.play(start, rate))
    }

    func change(rate: Double) { calls.append(.rate(rate)) }

    func change(gain: Double) { calls.append(.gain(gain)) }

    func pause() {
        isSounding = false
        calls.append(.pause)
    }

    func unload() {
        isSounding = false
        calls.append(.unload)
    }

    func advance(to time: TimeInterval) {
        position = time
        ticked?(time)
    }
}

@MainActor
private struct Stage {
    let store: MeetingStore
    let meetings: MeetingsModel
    let conversions = Conversions()
    let player = FakePlayer()
    let playback: PlaybackModel
    let said = OSAllocatedUnfairLock(initialState: [String]())

    init() throws {
        let folder = Scratch.folder.appending(path: "playback")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = MeetingStore(root: folder.appending(path: "Meetings"))
        let engines = EnginesModel(
            registry: EngineRegistry(
                store: EngineSettingsStore(file: folder.appending(path: "engines.json")), keys: MemoryKeyStore()),
            defaults: try Scratch.defaults())
        meetings = MeetingsModel(
            engines: engines,
            transcriber: Transcriber(
                store: store, client: EngineClient(session: StubProtocol.session()),
                workFolder: folder.appending(path: "upload"), convert: conversions.convert),
            notices: try .fake(), defaults: try Scratch.defaults()
        ) { [said] text, _ in said.withLock { $0.append(text) } }
        playback = PlaybackModel(meetings: meetings, player: player)
        Scratch.beforeCleanup { await engines.waitForSaves() }
    }

    @discardableResult
    func addMeeting(_ title: String, length: TimeInterval = 200, hasAudio: Bool = true) async throws -> UUID {
        let meeting = Meeting(title: title, createdAt: .now, origin: .imported("\(title).mp3"), duration: length)
        try await store.create(meeting)
        if hasAudio { try Data("audio".utf8).write(to: store.audioURL(for: meeting.id)) }
        return meeting.id
    }

    func show(_ id: UUID?) {
        meetings.open(id)
        playback.open(meetings.playable)
    }

    func openReady(_ id: UUID) async throws {
        show(id)
        try await wait { playback.audio == .ready }
    }

    func readMeeting(_ segments: [Segment], timing: Timing = .segment, hasAudio: Bool = true) async throws -> UUID {
        let length = (segments.compactMap(\.end).max() ?? 0) + 30
        let id = try await addMeeting("Read", length: length, hasAudio: hasAudio)
        let engine = EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m")
        try await store.saveTranscript(
            Transcript(createdAt: .now, engine: engine, timing: timing, segments: segments), responses: [], for: id)
        await meetings.load()
        show(id)
        if hasAudio { try await wait { playback.audio == .ready } }
        await meetings.read(try #require(meetings.meeting(id)))
        return id
    }

    func oneMeeting(length: TimeInterval = 200) async throws -> UUID {
        let id = try await addMeeting("One", length: length)
        await meetings.load()
        try await openReady(id)
        return id
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct PlaybackTests {
    private let stage: Stage

    private var store: MeetingStore { stage.store }
    private var meetings: MeetingsModel { stage.meetings }
    private var player: FakePlayer { stage.player }
    private var playback: PlaybackModel { stage.playback }

    init() throws {
        stage = try Stage()
    }

    private func sampled() async throws -> ClosedRange<TimeInterval> {
        let id = try await stage.readMeeting([
            Segment(start: 0, end: 0.1, speaker: "speaker_1", text: "Oui."),
            Segment(start: 10, end: 12, speaker: "speaker_2", text: "Une longue réponse."),
            Segment(start: 20, end: 20.3, speaker: "speaker_1", text: "D’accord, merci."),
        ])
        let text = try #require(meetings.text(of: id))
        #expect(text.longestPassage(of: .number(2)) == 10...12)
        return try #require(text.longestPassage(of: .number(1)))
    }

    @Test func aSamplePlaysTheLongestPassageOfAVoiceThenGoesBack() async throws {
        let span = try await sampled()
        #expect(span == 20...20.3)
        playback.move(to: 50)

        playback.playSample(span)
        #expect(player.plays.last == .play(20, 1))
        #expect(playback.isPlaying)
        #expect(playback.sample != nil)
        player.advance(to: 20.2)
        try await wait { playback.sample == nil }

        #expect(playback.position == 50)
        #expect(!playback.isPlaying)
        #expect(!player.isSounding)
        #expect(meetings.playbackMemory.position(of: try #require(playback.meeting?.id)) == 50)
    }

    @Test func aSampleDuringPlaybackPicksUpWhereItWas() async throws {
        let span = try await sampled()
        playback.play(from: 30)
        player.position = 31

        playback.playSample(span)
        playback.playSample(span)
        try await wait { playback.sample == nil }

        #expect(playback.isPlaying)
        #expect(player.plays.last == .play(31, 1))
    }

    @Test func aRecordingOrAnotherMeetingDuringASampleGoesBackFirst() async throws {
        let span = try await sampled()
        playback.move(to: 40)
        playback.playSample(span)

        meetings.startsRecording(UUID())

        #expect(playback.sample == nil)
        #expect(playback.position == 40)
        #expect(!playback.isPlaying)
        #expect(meetings.playbackMemory.position(of: try #require(playback.meeting?.id)) == 40)
        meetings.recordingDidNotStart()
    }

    @Test func stoppingOrAnotherCommandEndsTheSample() async throws {
        let span = try await sampled()
        playback.move(to: 50)

        playback.playSample(span)
        playback.endSample()
        #expect(playback.position == 50)
        #expect(!playback.isPlaying)

        playback.playSample(span)
        player.position = 20.1
        playback.toggle()
        #expect(playback.sample == nil)
        #expect(!playback.isPlaying)
        #expect(playback.position == 20.1)
    }

    @Test func playingPausingAndPlayingAgainGoesOnFromTheSamePlace() async throws {
        _ = try await stage.oneMeeting()

        playback.toggle()
        #expect(playback.isPlaying)
        #expect(player.plays == [.play(0, 1)])
        player.advance(to: 12)
        #expect(playback.position == 12)
        player.position = 12.6
        playback.toggle()
        #expect(!playback.isPlaying)
        #expect(playback.position == 12.6)
        #expect(!player.isSounding)

        playback.toggle()
        #expect(player.plays.last == .play(12.6, 1))
    }

    @Test func aPressBeforeTheFileIsOpenShowsAtOnceAndPlaysOnceItIs() async throws {
        let id = try await stage.addMeeting("One")
        await meetings.load()
        player.isHeld = true
        stage.show(id)

        #expect(playback.canPlay)
        playback.toggle()
        #expect(playback.isPlaying)
        #expect(!playback.isMoving)
        #expect(player.plays.isEmpty)

        player.isHeld = false
        try await wait { playback.audio == .ready }
        #expect(player.plays == [.play(0, 1)])
        #expect(playback.isMoving)
    }

    @Test func playingFromATimeStartsThereWhetherItPlaysOrNot() async throws {
        _ = try await stage.oneMeeting()
        playback.play(from: 43)
        #expect(playback.isPlaying)
        #expect(player.plays == [.play(43, 1)])
        playback.play(from: 12)
        #expect(player.plays == [.play(43, 1), .play(12, 1)])

        meetings.startsRecording(UUID())
        playback.play(from: 60)
        #expect(!playback.isPlaying)
        #expect(playback.position == 12)
    }

    private let passages = [
        Segment(start: 10, end: 14, speaker: "a", text: "On commence."),
        Segment(start: 20, end: 24, speaker: "b", text: "D’accord."),
        Segment(start: 40, end: 44, speaker: "a", text: "Ensuite, le budget."),
    ]

    @Test func theArrowsWithOptionGoFromPassageToPassage() async throws {
        _ = try await stage.readMeeting(passages)
        #expect(playback.can(.nextPassage))
        playback.perform(.nextPassage)
        #expect(playback.position == 10)
        playback.perform(.nextPassage)
        playback.perform(.nextPassage)
        #expect(playback.position == 40)
        playback.perform(.nextPassage)
        #expect(playback.position == 40)

        playback.move(to: 42)
        playback.perform(.previousPassage)
        #expect(playback.position == 40)
        playback.move(to: 41)
        playback.perform(.previousPassage)
        #expect(playback.position == 20)
        #expect(
            stage.said.withLock { $0.last }
                == localized("\("\(localized("Voice \(2)")), \(Wording.spokenLength(20))"): \("D’accord.")"))

        playback.play()
        let said = stage.said.withLock { $0.count }
        playback.perform(.nextPassage)
        #expect(player.plays.last == .play(40, 1))
        #expect(stage.said.withLock { $0.count } == said)
    }

    @Test func quickRepliesCanBeWalkedBackOneByOne() async throws {
        _ = try await stage.readMeeting([
            Segment(start: 0.4, end: 1, speaker: "a", text: "Oui."),
            Segment(start: 1.2, end: 2, speaker: "b", text: "Alors ?"),
            Segment(start: 2.0, end: 3, speaker: "a", text: "Bien."),
        ])
        playback.move(to: 2)
        playback.perform(.previousPassage)
        #expect(playback.position == 1.2)
        playback.perform(.previousPassage)
        #expect(playback.position == 0.4)
        playback.perform(.previousPassage)
        #expect(playback.position == 0.4)
    }

    @Test func playingFromTheVeryEndDoesNotStartOver() async throws {
        _ = try await stage.oneMeeting()
        playback.play(from: 200)
        #expect(playback.position > 199)
        #expect(playback.isPlaying)
    }

    @Test func thePassagesCanBeWalkedWithoutSound() async throws {
        _ = try await stage.readMeeting(passages, hasAudio: false)
        try await wait { playback.audio == .missing }
        #expect(!playback.can(.toggle))
        #expect(playback.can(.nextPassage))
        playback.perform(.nextPassage)
        #expect(playback.position == 10)

        meetings.startsRecording(UUID())
        playback.perform(.nextPassage)
        #expect(playback.position == 20)
        #expect(player.plays.isEmpty)
    }

    @Test func withoutTimesThereIsNoPassageToGoTo() async throws {
        _ = try await stage.readMeeting(passages.map { Segment(text: $0.text) }, timing: .none)
        #expect(!playback.can(.nextPassage))
        #expect(!playback.can(.previousPassage))
        playback.perform(.nextPassage)
        #expect(playback.position == 0)
    }

    @Test func stepsStayInsideTheAudio() async throws {
        _ = try await stage.oneMeeting(length: 12)

        playback.move(by: -5)
        #expect(playback.position == 0)
        playback.move(by: 5)
        playback.move(by: 5)
        #expect(playback.position == 10)
        playback.move(by: 5)
        #expect(playback.position == 12)
        #expect(player.plays.isEmpty)
    }

    @Test func steppingWhilePlayingStartsFromWhatIsHeardNow() async throws {
        _ = try await stage.oneMeeting()

        playback.toggle()
        player.advance(to: 30)
        player.position = 30.5
        playback.move(by: 5)
        #expect(playback.isPlaying)
        #expect(player.plays.last == .play(35.5, 1))
        playback.move(by: -5)
        #expect(player.plays.last == .play(30.5, 1))
    }

    @Test func voiceOverCanMoveTheReadingPosition() async throws {
        let stage = try Stage()
        _ = try await stage.oneMeeting()
        let track = PlayerTrackView(playback: stage.playback) { _ in }

        #expect(track.isAccessibilityEnabled())
        #expect(track.accessibilityPerformIncrement())
        #expect(stage.playback.position == 5)
    }

    @Test func thePlayheadWaitsForTheSoundAndNeverGoesBack() async throws {
        let stage = try Stage()
        _ = try await stage.oneMeeting()
        let playback = stage.playback
        let track = PlayerTrackView(playback: playback) { _ in }
        track.frame = CGRect(x: 0, y: 0, width: 400 + PlayerSize.trackInset * 2, height: PlayerSize.scrubber)
        track.layoutSubtreeIfNeeded()
        func show() {
            track.show(
                PlayerTrack.Shown(
                    position: playback.shownPosition, length: playback.length,
                    rate: playback.isMoving ? playback.rate : 0, gaps: []))
        }

        playback.move(to: 50)
        playback.play()
        show()
        track.soundMoved()
        #expect(abs(track.playhead - 100) < 0.001)

        stage.player.advance(to: 51)
        stage.player.position = 51.4
        show()
        track.soundMoved()
        #expect(abs(track.playhead - 102.8) < 0.001)

        playback.change(rate: 2)
        show()
        #expect(abs(track.playhead - 102.8) < 0.001)

        playback.perform(.forward)
        show()
        track.soundMoved()
        #expect(abs(track.playhead - 112.8) < 0.001)

        stage.player.position = 57
        playback.pause()
        show()
        #expect(abs(track.playhead - 114) < 0.001)
    }

    @Test(arguments: [600.0, 11_000])
    func theTrackKeepsItsPlaceWhileTheTimeGrows(length: TimeInterval) async throws {
        let id = try await stage.oneMeeting(length: length)
        let host = NSHostingView(rootView: PlayerBar(playback: playback, meetings: meetings, id: id))
        host.frame = CGRect(x: 0, y: 0, width: PlayerSize.minWidth, height: PlayerSize.height)
        func track() throws -> CGRect {
            host.layoutSubtreeIfNeeded()
            let track = try #require(Self.track(in: host))
            return track.convert(track.bounds, to: host)
        }

        let start = try track()
        #expect(start.width >= PlayerSize.minScrubber)
        playback.move(to: length)
        #expect(try track() == start)
    }

    private static func track(in view: NSView) -> PlayerTrackView? {
        view as? PlayerTrackView ?? view.subviews.lazy.compactMap(track).first
    }

    @Test(arguments: [(420.0, 16.0), (450, 31), (476, 44), (900, 44)])
    func aNarrowPageGivesItsMarginsToThePlayer(width: CGFloat, margin: CGFloat) {
        #expect(PlayerHost.margin(in: width) == margin)
    }

    @Test func playingAfterTheEndStartsOver() async throws {
        let id = try await stage.oneMeeting()

        playback.toggle()
        player.advance(to: 199)
        player.stopped?(.ended)
        #expect(!playback.isPlaying)
        #expect(playback.position == 200)
        #expect(meetings.playbackMemory.position(of: id) == 200)

        playback.toggle()
        #expect(player.plays.last == .play(0, 1))
    }

    @Test func theLengthIsTheOneOfTheFileNotTheOneWrittenAtTheImport() async throws {
        let id = try await stage.addMeeting("Badly estimated", length: 2_263)
        await meetings.load()
        meetings.playbackMemory.keep(1_900, of: id)
        player.duration = 300
        player.isHeld = true
        stage.show(id)
        #expect(playback.length == 2_263)

        player.isHeld = false
        try await wait { playback.audio == .ready }
        #expect(playback.length == 300)
        #expect(playback.position == 300)
        playback.move(to: 1_131)
        #expect(playback.position == 300)
    }

    @Test func movingToTheEndWhilePlayingStops() async throws {
        _ = try await stage.oneMeeting()

        playback.toggle()
        playback.move(to: 500)
        #expect(!playback.isPlaying)
        #expect(playback.position == 200)
        #expect(!player.isSounding)
    }

    @Test func theSpeedChangesAtOnce() async throws {
        _ = try await stage.oneMeeting()

        playback.toggle()
        player.position = 4
        playback.change(rate: 1.5)
        #expect(playback.rate == 1.5)
        #expect(playback.position == 4)
        #expect(player.calls.last == .rate(1.5))

        playback.toggle()
        playback.toggle()
        #expect(player.plays.last == .play(4, 1.5))
    }

    @Test func aMeetingNeverPlayedOpensAtNormalSpeed() async throws {
        let one = try await stage.addMeeting("One")
        let two = try await stage.addMeeting("Two")
        await meetings.load()
        try await stage.openReady(one)
        playback.change(rate: 2)

        try await stage.openReady(two)
        #expect(playback.rate == 1)
        playback.toggle()
        #expect(player.plays.last == .play(0, 1))
    }

    @Test func eachMeetingGetsItsOwnSpeedBack() async throws {
        let one = try await stage.addMeeting("One")
        let two = try await stage.addMeeting("Two")
        await meetings.load()
        try await stage.openReady(one)
        playback.speed.wrappedValue = 2
        try await stage.openReady(two)
        playback.speed.wrappedValue = 0.75

        try await stage.openReady(one)
        #expect(playback.speed.wrappedValue == 2)
        playback.toggle()
        #expect(player.plays.last == .play(0, 2))

        let relaunched = PlaybackModel(meetings: meetings, player: FakePlayer())
        #expect(relaunched.rate == 1)
        relaunched.open(meetings.playable)
        #expect(relaunched.rate == 2)
        stage.show(two)
        relaunched.open(meetings.playable)
        #expect(relaunched.rate == 0.75)
    }

    @Test func theSpeedWaitsForAMeeting() async throws {
        let id = try await stage.addMeeting("One")
        await meetings.load()
        playback.change(rate: 2)
        #expect(playback.rate == 1)

        try await stage.openReady(id)
        #expect(playback.rate == 1)
        playback.change(rate: 1.5)
        stage.show(nil)
        #expect(playback.rate == 1)
    }

    @Test func theVolumeChangesAtOnceAndIsKeptForTheNextMeetingAndLaunch() async throws {
        let one = try await stage.addMeeting("One")
        let two = try await stage.addMeeting("Two")
        await meetings.load()
        #expect(playback.volume == 1)
        #expect(player.calls.first == .gain(1))
        try await stage.openReady(one)

        playback.toggle()
        playback.change(volume: 0.5)
        #expect(playback.volume == 0.5)
        #expect(player.calls.last == .gain(0.25))
        #expect(playback.isPlaying)

        try await stage.openReady(two)
        #expect(playback.volume == 0.5)

        let next = FakePlayer()
        #expect(PlaybackModel(meetings: meetings, player: next).volume == 0.5)
        #expect(next.calls == [.gain(0.25)])
    }

    @Test func theVolumeStaysBetweenSilenceAndFullAndMovesByTenths() async throws {
        _ = try await stage.oneMeeting()
        let calls = player.calls.count
        playback.change(volumeBy: 1)
        playback.change(volume: 1.4)
        #expect(player.calls.count == calls)
        #expect(meetings.playbackMemory.volume == 1)

        playback.change(volumeBy: -1)
        #expect(playback.volume == 0.9)
        playback.change(volume: 0.333)
        #expect(playback.volume == 0.33)
        playback.change(volumeBy: -4)
        #expect(playback.volume == 0)
        playback.change(volume: -2)
        #expect(playback.volume == 0)
        #expect(player.calls.last == .gain(0))
        playback.change(volumeBy: 1)
        #expect(playback.volume == 0.1)
    }

    @Test func theVolumeIsHeardLouderAtTheTopThanItsShareOfTheBar() {
        #expect(PlaybackModel.gain(of: 0) == 0)
        #expect(PlaybackModel.gain(of: 0.5) == 0.25)
        #expect(PlaybackModel.gain(of: 1) == 1)
    }

    @Test(
        arguments: [
            (nil, 1), (0.3, 0.3), (0.0, 0), (7.0, 1), (-1.0, 0), (Double.nan, 1), (Double.infinity, 1),
        ] as [(Double?, Double)])
    func aKeptVolumeIsReadBackWithinBounds(kept: Double?, read: Double) throws {
        let defaults = try Scratch.defaults()
        if let kept { defaults.set(kept, forKey: PlaybackMemory.volumeKey) }
        #expect(PlaybackMemory(defaults: defaults).volume == read)
        defaults.set("loud", forKey: PlaybackMemory.volumeKey)
        #expect(PlaybackMemory(defaults: defaults).volume == 1)
    }

    @Test func anUnknownKeptSpeedIsIgnored() throws {
        let defaults = try Scratch.defaults()
        let memory = PlaybackMemory(defaults: defaults)
        let id = UUID()
        #expect(memory.rate(of: id) == 1)
        defaults.set([id.uuidString: 7.0], forKey: PlaybackMemory.ratesKey)
        #expect(memory.rate(of: id) == 1)
    }

    @Test func theOldSharedSpeedIsDropped() throws {
        let defaults = try Scratch.defaults()
        defaults.set(2.0, forKey: "playbackRate")
        let memory = PlaybackMemory(defaults: defaults)
        #expect(defaults.object(forKey: "playbackRate") == nil)
        #expect(memory.rate(of: UUID()) == 1)
    }

    @Test func openingAnotherMeetingStopsAndKeepsThePlace() async throws {
        let one = try await stage.addMeeting("One")
        let two = try await stage.addMeeting("Two")
        await meetings.load()
        try await stage.openReady(one)

        playback.toggle()
        player.position = 42
        stage.show(two)
        #expect(!playback.isPlaying)
        #expect(!player.isSounding)
        #expect(playback.position == 0)

        stage.show(one)
        #expect(playback.position == 42)
        #expect(!playback.isPlaying)
    }

    @Test func aFileOpenedTooLateDoesNotReplaceTheOneOnScreen() async throws {
        let one = try await stage.addMeeting("One")
        let two = try await stage.addMeeting("Two", hasAudio: false)
        await meetings.load()
        player.isHeld = true
        stage.show(one)
        try await wait { player.calls.contains(.load(one.uuidString)) }
        stage.show(two)
        player.isHeld = false

        try await wait { playback.audio == .missing }
        #expect(playback.meeting?.id == two)
        #expect(player.plays.isEmpty)
    }

    @Test func whatAClosedMeetingLacksIsNotSaidOfTheNextOne() async throws {
        let lacking = try await stage.addMeeting("Lacking", hasAudio: false)
        let whole = try await stage.addMeeting("Whole")
        await meetings.load()
        player.isHeld = true
        stage.show(lacking)
        stage.show(whole)

        try await wait { player.calls.contains(.load(whole.uuidString)) }
        #expect(playback.audio == .loading)
        player.isHeld = false
        try await wait { playback.audio == .ready }
    }

    @Test func startingARecordingStopsThePlaybackAndItCannotStartAgain() async throws {
        let id = try await stage.oneMeeting()

        playback.toggle()
        player.position = 20
        meetings.startsRecording(UUID())
        #expect(!playback.isPlaying)
        #expect(!player.isSounding)
        #expect(playback.position == 20)
        #expect(meetings.playbackMemory.position(of: id) == 20)

        let before = player.calls
        #expect(!playback.canPlay)
        playback.toggle()
        playback.move(by: 5)
        #expect(!playback.isPlaying)
        #expect(playback.position == 20)
        #expect(player.calls == before)

        meetings.recordingDidNotStart()
        #expect(playback.canPlay)
        playback.toggle()
        #expect(player.plays.last == .play(20, 1))
    }

    @Test func aRecordingStartedDuringADragGivesThePositionBack() async throws {
        _ = try await stage.oneMeeting()
        playback.move(to: 20)
        playback.scrubbed = 90
        meetings.startsRecording(UUID())
        #expect(playback.scrubbed == nil)
        #expect(playback.position == 20)
    }

    @Test func aRecordingStartedWhileTheFileOpensStaysSilent() async throws {
        let id = try await stage.addMeeting("One")
        await meetings.load()
        player.isHeld = true
        stage.show(id)
        playback.toggle()
        meetings.startsRecording(UUID())
        player.isHeld = false

        try await wait { playback.audio == .ready }
        #expect(player.plays.isEmpty)
    }

    @Test func aMissingFileIsToldApartFromADamagedOne() async throws {
        let missing = try await stage.addMeeting("Missing", hasAudio: false)
        let damaged = try await stage.addMeeting("Damaged")
        await meetings.load()
        player.failure = AudioPlayerError.notPlayable

        stage.show(missing)
        playback.toggle()
        try await wait { playback.audio == .missing }
        #expect(!playback.isPlaying)
        #expect(!playback.canPlay)

        stage.show(damaged)
        try await wait { playback.audio == .unreadable }
        #expect(!playback.canPlay)
    }

    @Test func aFileThatFailsWhilePlayingStopsAndSaysSo() async throws {
        _ = try await stage.oneMeeting()
        playback.toggle()
        player.advance(to: 3)
        player.stopped?(.failed)
        #expect(!playback.isPlaying)
        #expect(playback.audio == .unreadable)
    }

    @Test func aDeletedMeetingIsStillPlayedFromItsFolder() async throws {
        let id = try await stage.oneMeeting()
        playback.move(to: 30)

        meetings.moveToTrash(id)
        playback.open(meetings.playable)
        #expect(playback.meeting == nil)
        meetings.show(.recentlyDeleted)
        playback.open(meetings.playable)
        #expect(playback.position == 30)
        try await wait { playback.audio == .ready }
        #expect(await store.audioToPlay(for: id) == store.deletedFolder(for: id).appending(path: "audio.m4a"))
    }

    @Test func erasingAMeetingForgetsItsPlaceAndSpeedButDeletingDoesNot() async throws {
        let id = try await stage.oneMeeting()
        playback.toggle()
        player.position = 50
        playback.change(rate: 1.5)
        meetings.moveToTrash(id)
        playback.open(meetings.playable)
        #expect(meetings.playbackMemory.position(of: id) == 50)
        #expect(meetings.playbackMemory.rate(of: id) == 1.5)

        meetings.show(.recentlyDeleted)
        playback.open(meetings.playable)
        try await wait { playback.audio == .ready }
        playback.toggle()
        player.position = 60
        meetings.erase([id])
        playback.open(meetings.playable)
        #expect(!player.isSounding)
        #expect(meetings.playbackMemory.position(of: id) == 0)
        #expect(meetings.playbackMemory.rate(of: id) == 1)
    }

    @Test func nothingToPlayUntilTheAudioIsInPlace() async throws {
        let source = try audio("call.wav")
        stage.conversions.hold("call.wav")
        let id = try #require(meetings.importFiles([source]).first)
        try await wait { (meetings.meeting(id)?.duration ?? 0) > 0 }
        #expect(meetings.playable == nil)

        stage.conversions.release()
        try await wait { meetings.jobs.isEmpty }
        #expect(meetings.playable?.id == id)

        let recorded = Meeting(title: "Call", createdAt: .now, origin: Origin(kind: .recorded), duration: 0)
        #expect(meetings.playable(recorded) == nil)
    }

    @Test func theRealPlayerOpensAudioAndRefusesTheRest() async throws {
        let real = AudioPlayer()
        let sound = Scratch.folder.appending(path: "audio.m4a")
        _ = try await AudioTranscoder.transcode(try audio("tone.wav"), to: sound, format: .playback)
        real.change(gain: 0.25)
        let length = try await real.load(sound)
        #expect(abs(length - 1) < 0.1)
        #expect(real.position == 0)
        #expect(real.player?.volume == 0.25)
        real.change(gain: 0.5)
        #expect(real.player?.volume == 0.5)
        real.unload()

        let damaged = Scratch.folder.appending(path: "damaged.m4a")
        try Data(repeating: 7, count: 5_000).write(to: damaged)
        await #expect(throws: (any Error).self) { _ = try await real.load(damaged) }
        await #expect(throws: (any Error).self) {
            _ = try await real.load(Scratch.folder.appending(path: "absent.m4a"))
        }
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct VolumeControlTests {
    nonisolated private static let up = "\u{F700}"
    nonisolated private static let down = "\u{F701}"
    nonisolated private static let left = "\u{F702}"
    nonisolated private static let right = "\u{F703}"
    nonisolated private static let home = "\u{F729}"
    nonisolated private static let end = "\u{F72B}"

    private let stage: Stage
    private let window = NSWindow(
        contentRect: CGRect(x: 200, y: 200, width: 300, height: 200), styleMask: [], backing: .buffered, defer: false)
    private let anchor = NSView(frame: CGRect(x: 40, y: 20, width: 34, height: 30))

    private var playback: PlaybackModel { stage.playback }

    init() async throws {
        stage = try Stage()
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(anchor)
        _ = try await stage.oneMeeting()
    }

    private func open(post: @escaping (NSEvent) -> Void = { _ in }) -> VolumeSession {
        let session = VolumeSession(playback: playback, anchor: anchor, post: post) {}
        session.begin()
        return session
    }

    private func key(_ characters: String, modifiers: NSEvent.ModifierFlags = [], in target: NSWindow) throws -> NSEvent
    {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: target.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
    }

    private func scroll(in target: NSWindow) throws -> NSEvent {
        let made = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 4, wheel2: 0, wheel3: 0))
        made.location = target.convertPoint(toScreen: CGPoint(x: 10, y: 10))
        return try #require(NSEvent(cgEvent: made))
    }

    private func click(at point: CGPoint, in target: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: target.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test(arguments: [
        (up, VolumeKey.raise), (right, .raise), (down, .lower), (left, .lower), (home, .silence), (end, .loudest),
        ("\r", .close), ("\u{3}", .close), ("\u{1B}", .close), (" ", .close), ("\t", .leave), ("\u{19}", .leave),
    ])
    func keysOfTheVolumeBar(characters: String, expected: VolumeKey) {
        #expect(VolumeKey(characters: characters, modifiers: [.numericPad, .function]) == expected)
    }

    @Test(
        arguments: [(up, .command), (up, .option), (down, .control), ("a", [])] as [(String, NSEvent.ModifierFlags)])
    func otherKeysAreNotVolumeKeys(characters: String, modifiers: NSEvent.ModifierFlags) {
        #expect(VolumeKey(characters: characters, modifiers: modifiers) == nil)
    }

    @Test func theBarOpensAboveItsButtonAndTheArrowsMoveTheVolume() throws {
        let session = open()
        defer { session.end() }
        let panel = session.panel
        #expect(panel.isVisible)
        #expect(window.childWindows?.contains(panel) == true)
        #expect(panel.frame.minY >= window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).maxY)
        #expect(panel.frame.height == PlayerSize.volumeBar.height)
        #expect(PlaybackKeys.showsAPanel(window))
        #expect(!PlaybackKeys.showsAList(window))

        #expect(session.consumes(try key(Self.down, in: panel)))
        #expect(session.consumes(try key(Self.left, in: panel)))
        #expect(playback.volume == 0.8)
        #expect(session.consumes(try key(Self.up, in: panel)))
        #expect(playback.volume == 0.9)
        #expect(session.consumes(try key(Self.home, in: panel)))
        #expect(playback.volume == 0)
        #expect(session.consumes(try key(Self.end, in: panel)))
        #expect(playback.volume == 1)
        #expect(session.consumes(try key("x", in: panel)))
        #expect(panel.isVisible)
    }

    @Test(arguments: ["\u{1B}", "\r", " "])
    func aClosingKeyHidesTheBar(characters: String) throws {
        let session = open()
        #expect(session.consumes(try key(characters, in: session.panel)))
        #expect(!session.panel.isVisible)
        #expect(window.childWindows?.isEmpty != false)
        #expect(playback.volume == 1)
    }

    @Test func tabLeavesTheBarForTheNextControl() throws {
        var posted: [NSEvent] = []
        let session = open { posted.append($0) }
        #expect(session.consumes(try key("\t", in: session.panel)))
        #expect(!session.panel.isVisible)
        #expect(window.childWindows?.isEmpty != false)
        #expect(posted.map(\.characters) == ["\t"])
        #expect(posted.first?.windowNumber == window.windowNumber)
    }

    @Test func aPlaybackKeyClosesTheBarAndReachesThePlayer() throws {
        var posted: [NSEvent] = []
        let session = open { posted.append($0) }
        #expect(session.consumes(try key(Self.left, modifiers: [.option, .numericPad, .function], in: session.panel)))
        #expect(!session.panel.isVisible)
        #expect(posted.map(\.charactersIgnoringModifiers) == [Self.left])
        #expect(posted.first?.windowNumber == window.windowNumber)
        #expect(posted.first?.modifierFlags.contains(.option) == true)
        #expect(playback.volume == 1)
    }

    @Test func scrollingElsewhereClosesTheBarAndStillScrolls() throws {
        let session = open()
        #expect(!session.consumes(try scroll(in: window)))
        #expect(!session.panel.isVisible)
    }

    @Test(arguments: [NSWindow.didResizeNotification, NSWindow.willCloseNotification])
    func changingTheWindowClosesTheBar(change: Notification.Name) {
        let session = open()
        NotificationCenter.default.post(name: change, object: window)
        #expect(!session.panel.isVisible)
    }

    @Test func leavingTheAppOrTheBarClosesIt() {
        let first = open()
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        #expect(!first.panel.isVisible)
        let second = open()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(second.panel.isVisible)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: second.panel)
        #expect(!second.panel.isVisible)
    }

    @Test func aShortcutClosesTheBarAndGoesThrough() throws {
        let session = open()
        #expect(!session.consumes(try key("q", modifiers: .command, in: session.panel)))
        #expect(!session.panel.isVisible)
    }

    @Test func aClickOnTheButtonClosesTheBarWithoutReopeningIt() throws {
        let session = open()
        #expect(session.consumes(try click(at: CGPoint(x: 50, y: 30), in: window)))
        #expect(!session.panel.isVisible)
    }

    @Test func aClickElsewhereClosesTheBarAndStillCounts() throws {
        let session = open()
        #expect(!session.consumes(try click(at: CGPoint(x: 250, y: 150), in: window)))
        #expect(!session.panel.isVisible)
    }

    @Test func aClickInTheBarKeepsItOpen() throws {
        let session = open()
        defer { session.end() }
        #expect(!session.consumes(try click(at: CGPoint(x: 10, y: 60), in: session.panel)))
        #expect(session.panel.isVisible)
    }

    @Test func thePresenterOpensOneBarAndForgetsItOnceClosed() {
        let presenter = VolumePresenter()
        presenter.anchor = anchor
        presenter.open(for: playback)
        let first = presenter.session
        presenter.open(for: playback)
        #expect(presenter.isOpen)
        #expect(presenter.session === first)
        presenter.close()
        #expect(!presenter.isOpen)
        #expect(presenter.session == nil)
        #expect(first?.panel.isVisible == false)
    }

    @Test func aPointOnTheBarIsAVolume() {
        #expect(VolumeBar.volume(at: 0, travel: 100) == 1)
        #expect(VolumeBar.volume(at: 100, travel: 100) == 0)
        #expect(VolumeBar.volume(at: 25, travel: 100) == 0.75)
        #expect(VolumeBar.volume(at: -30, travel: 100) == 1)
        #expect(VolumeBar.volume(at: 130, travel: 100) == 0)
        #expect(VolumeBar.volume(at: 10, travel: 0) == 0)
    }

    @Test(arguments: [
        (0, ImageResource.volumeOff), (0.01, .volumeLow), (0.5, .volumeLow), (0.51, .volume), (1, .volume),
    ])
    func theIconFollowsTheVolume(volume: Double, icon: ImageResource) {
        #expect(VolumeButton.icon(for: volume) == icon)
    }
}

struct PlaybackTrackTests {
    @Test func aPointOnTheTrackIsATimeAndBack() {
        #expect(PlayerTrack.x(of: 50, length: 200, width: 400) == 100)
        #expect(PlayerTrack.time(at: 100, length: 200, width: 400) == 50)
        #expect(PlayerTrack.x(of: 500, length: 200, width: 400) == 400)
        #expect(PlayerTrack.time(at: -20, length: 200, width: 400) == 0)
        #expect(PlayerTrack.time(at: 900, length: 200, width: 400) == 200)
        #expect(PlayerTrack.x(of: 5, length: 0, width: 400) == 0)
        #expect(PlayerTrack.time(at: 5, length: 200, width: 0) == 0)
    }

    @Test func theTrackMarksWhatIsMissingButNotAMute() throws {
        var recording = Recording(startedAt: .now)
        let gaps: [(Recording.Track, Recording.Gap.Reason, ClosedRange<TimeInterval>)] = [
            (.microphone, .unavailable, 112...137), (.microphone, .muted, 150...190),
            (.system, .unavailable, 120...160), (.microphone, .unavailable, 195...197),
        ]
        for (track, reason, range) in gaps {
            try recording.openGap(track, reason, at: range.lowerBound)
            recording.closeGap(track, at: range.upperBound)
        }
        recording.stop(.user, at: 200)

        let missing = RecordingGaps(in: recording, lasting: 200)
        #expect(missing.voice == [112...137])
        #expect(missing.call == [120...160])
        #expect(missing.all == [112...160])

        let tips = [100, 115, 130, 150].map { PlaybackText.tip(at: $0, in: nil, gaps: missing) }
        #expect(
            tips == [
                "1:40", "1:55 · \(localized("your voice is missing"))",
                "2:10 · \(localized("your voice and the call are missing"))",
                "2:30 · \(localized("the call is missing"))",
            ])
    }

    @Test func thePlayerSaysWhatIsMissingWhileItCrossesAGap() {
        let gaps = RecordingGaps(voice: [112...137], call: [120...160])

        #expect(
            [0, 111, 112, 130, 150, 161].map { PlaybackText.missing(at: $0, in: gaps) } == [
                nil, nil, localized("your voice is missing"), localized("your voice and the call are missing"),
                localized("the call is missing"), nil,
            ])
    }

    @Test func theTipNamesWhoeverSpeaks() {
        let engine = EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m")
        let text = TranscriptText(
            Transcript(
                createdAt: .now, engine: engine, timing: .segment,
                segments: [
                    Segment(start: 0, end: 4, track: .system, speaker: "a", text: "On commence"),
                    Segment(start: 4, end: 9, track: .system, speaker: "a", text: "par le budget."),
                    Segment(start: 8, end: 12, track: .microphone, text: "D’accord."),
                ]))
        let names = [2, 7, 8.5, 12, 20].map { text.voiceName(at: $0) }
        #expect(names == [Voice.number(1).name, Voice.number(1).name, Voice.me.name, Voice.me.name, nil])
        #expect(PlaybackText.tip(at: 2, in: text, gaps: RecordingGaps()) == "0:02 · \(Voice.number(1).name)")
        #expect(
            PlaybackText.tip(at: 2, in: text, gaps: RecordingGaps(voice: [1...11]))
                == "0:02 · \(localized("your voice is missing"))")
    }

    @Test func aShortGapInALongCallCanBeSeenAndAimedAt() {
        let gap: ClosedRange<TimeInterval> = 1_800...1_812
        let dashes = PlayerTrack.dashes(for: gap, length: 3_600, width: 600)
        #expect(dashes == 300...309)
        #expect(PlayerTrack.dashes(for: 3_590...3_600, length: 3_600, width: 600) == 591...600)

        let gaps = RecordingGaps(voice: [gap])
        #expect(PlaybackText.tip(at: 1_780, in: nil, gaps: gaps) == "29:40")
        #expect(
            PlaybackText.tip(at: 1_780, within: 24, in: nil, gaps: gaps)
                == "29:40 · \(localized("your voice is missing"))")
    }

    @Test(arguments: [(0.0, 20.0), (10, 33), (50, 91)])
    func aGapEndsOnAWholeDash(start: TimeInterval, end: TimeInterval) {
        let dashes = PlayerTrack.dashes(for: start...end, length: 100, width: 600)
        let size = dashes.upperBound - dashes.lowerBound
        #expect((size + 3).truncatingRemainder(dividingBy: 6) == 0)
        #expect(abs(size - (end - start) * 6) <= 3)
    }

    @Test(arguments: [(0.75, "0.75×", "0,75×"), (1, "1×", "1×"), (2, "2×", "2×")])
    func speedsFollowTheLanguage(rate: Double, english: String, french: String) {
        #expect([english, french].contains(Wording.rate(rate)))
    }
}

@MainActor
private final class KeyWindow: NSWindow {
    private(set) var received: [UInt16] = []

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }

    override func sendEvent(_ event: NSEvent) {
        received.append(event.keyCode)
    }
}

private final class FocusedButton: NSButton {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct PlaybackKeysTests {
    private static let space: UInt16 = 49
    private static let tab: UInt16 = 48
    private static let back: UInt16 = 123
    private static let forward: UInt16 = 124
    private static let down: UInt16 = 125

    private let stage: Stage
    private let navigation = AppNavigation()
    private let keys: PlaybackKeys
    private let window = KeyWindow()

    private var meetings: MeetingsModel { stage.meetings }
    private var playback: PlaybackModel { stage.playback }

    init() async throws {
        stage = try Stage()
        keys = PlaybackKeys(playback: stage.playback, navigation: navigation)
        _ = try await stage.oneMeeting()
        playback.move(to: 50)
    }

    private func event(_ code: UInt16, in target: NSWindow, repeats: Bool = false) throws -> NSEvent {
        let (characters, modifiers): (String, NSEvent.ModifierFlags) =
            switch code {
            case Self.space: (" ", [])
            case Self.back: ("\u{F702}", [.option, .numericPad, .function])
            case Self.forward: ("\u{F703}", [.option, .numericPad, .function])
            case Self.down: ("\u{F701}", [.option, .numericPad, .function])
            default: ("\t", [])
            }
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: target.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: code))
    }

    private func press(_ code: UInt16, in target: NSWindow? = nil, repeats: Bool = false) throws -> Bool {
        let target = target ?? window
        return keys.consumes(try event(code, in: target, repeats: repeats), sentTo: target, main: window)
    }

    private func click() throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test func theKeysDriveThePlaybackFromTheWindow() throws {
        #expect(try press(Self.space))
        #expect(playback.isPlaying)
        #expect(try press(Self.space, repeats: true))
        #expect(playback.isPlaying)
        #expect(try press(Self.space))
        #expect(!playback.isPlaying)
        #expect(try press(Self.forward))
        #expect(try press(Self.forward, repeats: true))
        #expect(playback.position == 60)
        #expect(try press(Self.back))
        #expect(playback.position == 55)
        #expect(window.received.isEmpty)
    }

    @Test func aTextFieldKeepsItsKeys() throws {
        let field = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        for key in [Self.space, Self.back, Self.forward, Self.down] { #expect(try press(key)) }
        #expect(window.received == [Self.space, Self.back, Self.forward, Self.down])
        #expect(!playback.isPlaying)
        #expect(playback.position == 50)

        field.isEditable = false
        #expect(try press(Self.space))
        #expect(playback.isPlaying)
    }

    @Test func anotherWindowKeepsItsKeys() throws {
        let sheet = KeyWindow()
        for key in [Self.space, Self.forward] { #expect(try press(key, in: sheet)) }
        #expect(sheet.received == [Self.space, Self.forward])
        #expect(!playback.isPlaying)
        #expect(playback.position == 50)
    }

    @Test func aButtonReachedWithTabKeepsItsSpace() throws {
        let button = UUID()
        InputModality.shared.setPressable(button, isFocused: true)
        defer { InputModality.shared.setPressable(button, isFocused: false) }

        InputModality.shared.follow(try event(Self.tab, in: window))
        #expect(try press(Self.space))
        #expect(window.received == [Self.space])
        #expect(!playback.isPlaying)
        #expect(try press(Self.forward))
        #expect(playback.position == 55)

        InputModality.shared.follow(try click())
        InputModality.shared.follow(try event(Self.space, in: window))
        #expect(!InputModality.shared.isKeyboard)
        #expect(try press(Self.space))
        #expect(playback.isPlaying)
    }

    @Test func aSystemButtonReachedWithTabKeepsItsSpace() throws {
        let button = FocusedButton(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        window.contentView?.addSubview(button)
        #expect(window.makeFirstResponder(button))
        #expect(try press(Self.space))
        #expect(window.received == [Self.space])
        #expect(!playback.isPlaying)
    }

    @Test func anOpenListSeesTheKeysFirst() throws {
        let list = MenuListView(entries: [], label: "", navigator: MenuNavigator([]))
        let panel = MenuPanel(list: list, label: "", takesKeyboard: false)
        panel.isReleasedWhenClosed = false
        window.addChildWindow(panel, ordered: .above)
        defer { window.removeChildWindow(panel) }
        for key in [Self.space, Self.back] {
            #expect(try !press(key))
            #expect(try !press(key, in: panel))
        }
        #expect(window.received.isEmpty)
        #expect(playback.position == 50)
    }

    @Test func aPanelWithoutAFieldLeavesTheKeysToPlayback() throws {
        let panel = ReaderPanel(label: "", takesTyping: false)
        window.addChildWindow(panel, ordered: .above)
        defer { window.removeChildWindow(panel) }

        #expect(try press(Self.back, in: panel))
        #expect(playback.position == 45)
        #expect(try press(Self.space, in: panel))
        #expect(playback.isPlaying)
        #expect(window.received.isEmpty)
    }

    @Test func theNamePanelKeepsSpaceAndOptionArrowsForItsField() throws {
        let panel = ReaderPanel(label: "", takesTyping: true)
        let field = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        panel.contentView?.addSubview(field)
        #expect(panel.makeFirstResponder(field))
        window.addChildWindow(panel, ordered: .above)
        defer { window.removeChildWindow(panel) }

        for key in [Self.space, Self.back, Self.forward] { #expect(try press(key, in: panel)) }
        #expect(field.string == " ")
        let deletion = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\u{7F}",
                charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51))
        #expect(keys.consumes(deletion, sentTo: panel, main: window))
        #expect(!keys.consumes(deletion, sentTo: window, main: window))

        #expect(field.string.isEmpty)
        #expect(!playback.isPlaying)
        #expect(playback.position == 50)
        #expect(window.received.isEmpty)
    }

    @Test func anOpenVolumeBarSeesTheKeysFirst() throws {
        let panel = VolumePanel(playback: playback)
        window.addChildWindow(panel, ordered: .above)
        defer { window.removeChildWindow(panel) }
        for key in [Self.space, Self.back] {
            #expect(try !press(key))
            #expect(try !press(key, in: panel))
        }
        #expect(window.received.isEmpty)
        #expect(playback.position == 50)
    }

    @Test func withNothingToPlayTheKeysGoWhereTheyWouldHaveGone() throws {
        meetings.startsRecording(UUID())
        #expect(try press(Self.space))
        #expect(window.received == [Self.space])

        meetings.recordingDidNotStart()
        navigation.openSettings()
        #expect(try press(Self.forward))
        #expect(window.received == [Self.space, Self.forward])
        #expect(playback.position == 50)
    }

    @Test(
        arguments: [
            ("\u{F702}", [.option, .shift]), ("\u{F702}", []), (" ", .command), (" ", .shift), ("a", []),
        ] as [(String, NSEvent.ModifierFlags)])
    func otherKeysAreLeftAlone(characters: String, modifiers: NSEvent.ModifierFlags) {
        #expect(PlaybackCommand(characters: characters, modifiers: modifiers) == nil)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct FollowTests {
    private let stage: Stage
    private let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [], backing: .buffered, defer: true)

    private var playback: PlaybackModel { stage.playback }
    private var player: FakePlayer { stage.player }

    init() throws {
        stage = try Stage()
        window.isReleasedWhenClosed = false
    }

    private static func segments(_ count: Int = 60, words: Bool = false) -> [Segment] {
        (0..<count).map { index in
            let start = Double(index) * 10
            let text = "Passage \(index), on reprend le budget de la scène pour samedi."
            return Segment(
                start: start, end: start + 6, speaker: "speaker_\(index % 2)", text: text,
                words: words
                    ? text.split(separator: " ").enumerated().map {
                        Word(
                            start: start + Double($0.offset), end: start + Double($0.offset) + 0.8,
                            text: String($0.element))
                    } : nil)
        }
    }

    private func reader(
        _ segments: [Segment], timing: Timing = .segment
    ) async throws -> (TranscriptFollower, ReaderTextView, ReaderScrollView) {
        let id = try await stage.readMeeting(segments, timing: timing)
        let follower = TranscriptFollower(playback: playback, meeting: id)
        let host = NSHostingView(
            rootView: ReaderView(
                header: Color.clear.frame(height: 80), player: Color.clear,
                layout: stage.meetings.text(of: id)?.layout, play: { playback.play(from: $0) }, follower: follower))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let text = try #require(textView(in: host))
        let scroll = try #require(text.enclosingScrollView as? ReaderScrollView)
        return (follower, text, scroll)
    }

    private func textView(in view: NSView) -> ReaderTextView? {
        view as? ReaderTextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private func shown(_ text: ReaderTextView) -> String? {
        text.mark.map { mark in mark.ranges.map { (text.string as NSString).substring(with: $0) }.joined(separator: "|")
        }
    }

    private func word(_ text: ReaderTextView) -> String? {
        text.mark?.word.map { (text.string as NSString).substring(with: $0) }
    }

    @Test func theSentenceBeingSaidIsMarkedAndStaysMarkedInTheSilence() async throws {
        let (follower, text, _) = try await reader(Self.segments())
        follower.update()
        #expect(text.mark == nil)

        playback.play()
        follower.played()
        #expect(shown(text)?.hasPrefix("Passage 0,") == true)
        player.advance(to: 12)
        follower.update()
        #expect(shown(text)?.hasPrefix("Passage 1,") == true)
        #expect(word(text) == nil)
        player.advance(to: 18)
        follower.update()
        #expect(shown(text)?.hasPrefix("Passage 1,") == true)
        player.advance(to: 20)
        follower.update()
        #expect(shown(text)?.hasPrefix("Passage 2,") == true)

        playback.pause()
        follower.update()
        #expect(shown(text)?.hasPrefix("Passage 2,") == true)
    }

    @Test func theWordIsMarkedOnlyWhenTheEngineTimedIt() async throws {
        let (follower, text, _) = try await reader(Self.segments(words: true), timing: .word)
        playback.play()
        player.advance(to: 13.2)
        follower.update()
        #expect(word(text) == "reprend")
        player.advance(to: 19.5)
        follower.update()
        #expect(word(text) == "pour")
    }

    @Test func aWordIsFoundInAParagraphThatDoesNotOpenItsSegment() {
        let text = " Un.\n  Deux trois."
        let words = [
            Word(start: 5, end: 5.4, text: "Un."), Word(start: 6, end: 6.4, text: "Deux"),
            Word(start: 7, end: 7.4, text: "trois."),
        ]
        let layout = TranscriptLayout(
            Passage.passages(
                of: Transcript(
                    createdAt: .now, engine: EngineReference(name: "M", baseURL: URL(filePath: "/"), model: "m"),
                    timing: .word, segments: [Segment(start: 5, end: 8, text: text, words: words)])))
        let said = { (time: TimeInterval) in
            layout.timeline.mark(at: time)?.word.map { (layout.text.string as NSString).substring(with: $0) }
        }
        #expect(said(5.1) == "Un")
        #expect(said(6.1) == "Deux")
        #expect(said(7.1) == "trois")
    }

    @Test func overlappingVoicesGiveTheMarkBackToWhoeverStillSpeaks() {
        let sentences = [
            Sentence(segment: 0, start: 0, end: 10, ranges: [NSRange(location: 0, length: 5)], words: []),
            Sentence(segment: 1, start: 3, end: 4, ranges: [NSRange(location: 10, length: 5)], words: []),
            Sentence(segment: 2, start: 20, end: 20, ranges: [NSRange(location: 20, length: 5)], words: []),
        ]
        let timeline = Timeline(sentences)
        #expect(timeline.mark(at: 1)?.ranges.first?.location == 0)
        #expect(timeline.mark(at: 3.5)?.ranges.first?.location == 10)
        #expect(timeline.mark(at: 5)?.ranges.first?.location == 0)
        #expect(timeline.mark(at: 15)?.ranges.first?.location == 0)
        #expect(timeline.mark(at: 25)?.ranges.first?.location == 20)
        #expect(timeline.nextChange(after: 1) == 3)
        #expect(timeline.nextChange(after: 3.5) == 4)
        #expect(timeline.nextChange(after: 25) == nil)
        #expect(Timeline([]).mark(at: 3) == nil)
    }

    @Test func aSegmentInTwoParagraphsMarksBoth() {
        let passages = Passage.passages(
            of: Transcript(
                createdAt: .now, engine: EngineReference(name: "M", baseURL: URL(filePath: "/"), model: "m"),
                timing: .segment, segments: [Segment(start: 5, end: 9, text: "Un.\nDeux.")]))
        let layout = TranscriptLayout(passages)
        let mark = layout.timeline.mark(at: 6)
        #expect(mark?.ranges.map { (layout.text.string as NSString).substring(with: $0) } == ["Un.", "Deux."])
        #expect(layout.places.map(\.canStartHere) == [false, false])
    }

    @Test func theTextFollowsByStepsAndLetsTheReaderLookElsewhere() async throws {
        let (follower, text, scroll) = try await reader(Self.segments(200))
        let top = { scroll.contentView.bounds.minY }
        playback.play()
        follower.played()
        player.advance(to: 11)
        follower.update()
        #expect(top() == 0)

        player.advance(to: 151)
        follower.update()
        let focus = try #require(text.mark?.focus)
        let line = try #require(text.frame(of: focus))
        let height = scroll.contentView.bounds.height - scroll.contentInsets.bottom
        #expect(abs(line.minY - top() - height * 0.28) < 2)
        let followed = top()
        player.advance(to: 161)
        follower.update()
        #expect(top() == followed)

        scroll.contentView.scroll(to: CGPoint(x: 0, y: 6000))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(follower.away == .top)
        player.advance(to: 171)
        follower.update()
        #expect(abs(top() - 6000) < 1)

        follower.comeBack()
        #expect(follower.away == nil)
        let back = try #require(text.mark?.focus)
        #expect(abs((text.frame(of: back)?.minY ?? 0) - top() - height * 0.28) < 2)
    }

    @Test func aSelectionHoldsTheTextAndOffersTheWayBack() async throws {
        let (follower, text, scroll) = try await reader(Self.segments(200))
        playback.play()
        follower.played()
        text.setSelectedRange(NSRange(location: 40, length: 10))
        player.advance(to: 801)
        follower.update()
        #expect(scroll.contentView.bounds.minY == 0)
        #expect(follower.away == .bottom)

        follower.comeBack()
        #expect(text.selectedRange().length == 0)
        #expect(scroll.contentView.bounds.minY > 0)
        #expect(follower.away == nil)
    }

    @Test func aPassageAtTheVeryStartIsMarkedWhenReachedInPause() async throws {
        let (follower, text, _) = try await reader(Self.segments())
        playback.move(to: 5)
        playback.perform(.previousPassage)
        follower.moved()
        #expect(playback.position == 0)
        #expect(shown(text)?.hasPrefix("Passage 0,") == true)
    }

    @Test func leavingTheWindowStopsTheGlide() async throws {
        let (_, _, scroll) = try await reader(Self.segments(200))
        scroll.isSeen = { true }
        scroll.glides = { true }
        scroll.move { 300 }
        #expect(scroll.isGliding)
        window.contentView = nil
        #expect(!scroll.isGliding)
    }

    @Test func aJumpBringsTheTextEvenWhilePaused() async throws {
        let (follower, text, scroll) = try await reader(Self.segments(200))
        playback.play(from: 1500)
        playback.pause()
        follower.moved()
        #expect(scroll.contentView.bounds.minY > 0)
        #expect(shown(text)?.hasPrefix("Passage 150,") == true)
    }

    @Test func withReducedMotionTheTextJumpsAtOnce() async throws {
        let (_, _, scroll) = try await reader(Self.segments(200))
        scroll.isSeen = { true }
        scroll.glides = { true }
        scroll.move { 300 }
        #expect(scroll.contentView.bounds.minY == 0)
        scroll.glides = { false }
        scroll.move { 300 }
        #expect(scroll.contentView.bounds.minY == 300)
    }

    @Test func theArrowPointsToTheSentence() async throws {
        let (_, text, scroll) = try await reader(Self.segments(200))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 6000))
        scroll.reflectScrolledClipView(scroll.contentView)
        text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let early = (text.string as NSString).range(of: "Passage 2,")
        let late = (text.string as NSString).range(of: "Passage 190,")
        #expect(text.edge(hiding: early) == .top)
        #expect(text.edge(hiding: late) == .bottom)
        let shown = text.characterIndexForInsertion(at: CGPoint(x: 60, y: 6000 + 150))
        #expect(text.edge(hiding: NSRange(location: shown, length: 1)) == nil)
    }

    @Test func playingFromAPassageWorksFromTheMenuTheMarginAndVoiceOver() async throws {
        let (_, text, _) = try await reader(Self.segments())
        let body = (text.string as NSString).range(of: "Passage 3,")
        text.setSelectedRange(NSRange(location: body.location, length: 0))
        let actions = try #require(text.accessibilityCustomActions())
        #expect(actions.map(\.name) == [localized("Play from \(Wording.spokenLength(30))")])
        #expect(actions.first?.handler?() == true)
        #expect(player.plays.last == .play(30, 1))

        let point = try #require(text.frame(of: body)).origin.applying(.init(translationX: 4, y: 4))
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: text.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(text.menu(for: event))
        #expect(menu.items.first?.title == localized("Play from \(Wording.position(30))"))
        #expect(menu.items.count > 2)

        let time = (text.string as NSString).range(of: "0:40")
        let onTime = try #require(text.frame(of: time))
        let timeEvent = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: text.convert(CGPoint(x: onTime.midX, y: onTime.midY), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
        #expect(text.menu(for: timeEvent)?.items.map(\.title) == [localized("Play from \(Wording.position(40))")])

        text.play = nil
        #expect(text.accessibilityCustomActions() == nil)
        #expect(text.menu(for: timeEvent) == nil)
        #expect(text.menu(for: event)?.items.first?.title != localized("Play from \(Wording.position(30))"))
    }

    @Test func theMarginOffersToPlayAParagraphWithoutATime() async throws {
        let segments = [
            Segment(start: 0, end: 3, speaker: "a", text: "On commence."),
            Segment(start: 8, end: 12, speaker: "a", text: "Après une pause."),
        ]
        let (_, text, _) = try await reader(segments)
        let later = try #require(text.frame(of: (text.string as NSString).range(of: "Après")))
        text.pointAt(CGPoint(x: later.midX, y: later.midY))
        #expect(text.offeredStart == 8)
        let first = try #require(text.frame(of: (text.string as NSString).range(of: "commence")))
        text.pointAt(CGPoint(x: first.midX, y: first.midY))
        #expect(text.offeredStart == nil)
        text.pointAt(CGPoint(x: later.midX, y: later.midY))
        text.play = nil
        #expect(text.offeredStart == nil)
    }

    @Test func nothingIsOfferedUnderThePlayer() async throws {
        let segments = (0..<60).map {
            Segment(start: Double($0) * 10, end: Double($0) * 10 + 4, speaker: "a", text: "Passage \($0), on reprend.")
        }
        let (_, text, scroll) = try await reader(segments)
        let bottom = scroll.contentView.bounds.maxY - scroll.contentInsets.bottom
        text.pointAt(CGPoint(x: 100, y: bottom + 30))
        #expect(text.offeredStart == nil)
        text.pointAt(CGPoint(x: 100, y: bottom - 60))
        #expect(text.offeredStart != nil)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct NamingInTheTextTests {
    private let stage: Stage
    private let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [], backing: .buffered, defer: true)

    private var meetings: MeetingsModel { stage.meetings }
    private var playback: PlaybackModel { stage.playback }

    init() throws {
        stage = try Stage()
        window.isReleasedWhenClosed = false
    }

    private func segments(_ count: Int = 40) -> [Segment] {
        (0..<count).map { index in
            let start = Double(index) * 10
            return Segment(
                start: start, end: start + 6, speaker: "speaker_\(index % 2)",
                text: "Passage \(index), on reprend le budget de la scène pour samedi.")
        }
    }

    private func reader(_ count: Int = 40) async throws -> (UUID, VoiceNamer, ReaderTextView) {
        let id = try await stage.readMeeting(segments(count))
        let namer = VoiceNamer(meetings: meetings, playback: playback, meeting: id)
        let follower = TranscriptFollower(playback: playback, meeting: id)
        let host = NSHostingView(rootView: view(of: id, namer: namer, follower: follower))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let text = try #require(textView(in: host))
        return (id, namer, text)
    }

    private func view(of id: UUID, namer: VoiceNamer, follower: TranscriptFollower) -> some View {
        ReaderView(
            header: Color.clear.frame(height: 80), player: Color.clear, layout: meetings.text(of: id)?.layout,
            play: { playback.play(from: $0) }, follower: follower, namer: namer, canName: meetings.canName(id))
    }

    private func textView(in view: NSView) -> ReaderTextView? {
        view as? ReaderTextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private func refresh(_ text: ReaderTextView, _ id: UUID) {
        text.show(meetings.text(of: id)?.layout)
    }

    private func center(_ rect: CGRect?) throws -> CGPoint {
        let rect = try #require(rect)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    private func panels() -> [NSWindow] {
        window.childWindows?.filter { $0 is ReaderPanel } ?? []
    }

    @Test func aNameAndItsHintOpenThePanelAndClosingGivesTheNameBack() async throws {
        let (_, namer, text) = try await reader()
        let layout = try #require(text.transcript)
        let first = layout.heads[0]
        let third = layout.heads[2]

        #expect(text.head(at: try center(text.nameFrame(of: first))) == first)
        let line = try #require(text.frame(of: first.line))
        #expect(text.head(at: CGPoint(x: line.maxX + 20, y: line.midY)) == first)
        let thirdLine = try #require(text.frame(of: third.line))
        #expect(text.head(at: CGPoint(x: thirdLine.maxX + 20, y: thirdLine.midY)) == nil)
        #expect(text.head(at: try center(text.nameFrame(of: third))) == third)

        namer.open(first)
        #expect(text.drawing.hinted == [layout.heads[1].line.location])
        #expect(text.drawing.isLitOpen)
        meetings.finishTyping()
        #expect(text.drawing.hinted == [first.line.location, layout.heads[1].line.location])

        namer.open(third)
        #expect(panels().count == 1)
        #expect(text.namedHead == third)
        #expect(text.isBusy)
        meetings.finishTyping()
        #expect(panels().isEmpty)
        #expect(text.namedHead == nil)
        #expect(meetings.endTyping == nil)
    }

    @Test func escapeOutsideTheNameFieldClosesThePanelAndDropsWhatWasTyped() async throws {
        let (id, namer, text) = try await reader()
        let head = try #require(text.transcript?.heads.first)
        namer.open(head)
        namer.openDraft?.typed = "Camille"
        let panel = try #require(panels().first)
        panel.makeFirstResponder(nil)

        panel.cancelOperation(nil)

        #expect(panels().isEmpty)
        #expect(window.firstResponder === text)
        #expect(meetings.text(of: id)?.names.name(of: head.voice) != "Camille")
    }

    @Test func aTallPanelOpensAboveTheNameRatherThanOverThePlayer() async throws {
        let other = try await stage.addMeeting("Autre")
        let engine = EngineReference(name: "Mini", baseURL: URL(filePath: "/"), model: "m")
        let created = Date(timeIntervalSince1970: 1_796_982_072)
        try await stage.store.saveTranscript(
            Transcript(createdAt: created, engine: engine, timing: .segment, segments: []), responses: [], for: other)
        var edits = Edits(transcriptCreatedAt: created)
        for (number, name) in ["Camille", "Idriss", "Lina", "Salomé"].enumerated() {
            edits = edits.naming(VoiceLabel(track: nil, speaker: "speaker_\(number)"), name)
        }
        try await stage.store.save(edits, for: other, settingAside: false)
        let (_, namer, text) = try await reader()
        let screen = try #require(NSScreen.main).visibleFrame
        window.setFrame(CGRect(x: screen.minX, y: screen.minY + 300, width: 700, height: 360), display: false)
        window.contentView?.layoutSubtreeIfNeeded()
        let scroll = try #require(text.enclosingScrollView)
        let clip = scroll.contentView
        let head = try #require(text.transcript?.heads[10])

        namer.open(head)
        let panel = try #require(panels().first)
        try await wait { panel.frame.height > 150 }

        let floor = window.convertToScreen(
            CGRect(
                origin: clip.convert(
                    CGPoint(x: 0, y: clip.bounds.maxY - scroll.contentInsets.bottom), to: nil), size: .zero)
        ).minY
        #expect(panel.frame.minY >= floor - 0.5)
        meetings.finishTyping()
    }

    @Test func aMergedGroupLosesItsHintWhileOneOfItsVoicesIsNamed() async throws {
        let (id, namer, text) = try await reader()
        meetings.merge(.number(2), into: .number(1), of: id)
        refresh(text, id)
        let heads = try #require(text.transcript?.heads)
        #expect(text.drawing.hinted == [heads[0].line.location])

        namer.open(heads[1])

        #expect(text.drawing.hinted.isEmpty)
        meetings.finishTyping()
    }

    @Test func withoutNamingTheNamesAreText() async throws {
        let (_, _, text) = try await reader()
        let head = try #require(text.transcript?.heads.first)
        text.namer = nil

        #expect(text.head(at: try center(text.nameFrame(of: head))) == nil)
        #expect(text.drawing.hinted.isEmpty)
    }

    @Test func theHintIsBesideTheFirstTurnOfEachVoiceWithoutAName() async throws {
        let (id, _, text) = try await reader()
        let heads = try #require(text.transcript?.heads)
        #expect(text.drawing.hinted == [heads[0].line.location, heads[1].line.location])

        meetings.name(.number(1), of: id, as: "Camille")
        refresh(text, id)

        let renamed = try #require(text.transcript?.heads)
        #expect(text.drawing.hinted == [renamed[1].line.location])
    }

    @Test func aNameChangesInPlaceAndKeepsTheMarkAndTheScroll() async throws {
        let (id, _, text) = try await reader()
        let follower = TranscriptFollower(playback: playback, meeting: id)
        follower.reader = text
        playback.play(from: 31)
        follower.played()
        let scroll = try #require(text.enclosingScrollView)
        let top = scroll.contentView.bounds.minY
        let before = text.textStorage

        meetings.name(.number(2), of: id, as: "Idriss Ben Salah")
        refresh(text, id)

        #expect(text.textStorage === before)
        #expect(text.string == meetings.text(of: id)?.layout.text.string)
        #expect(text.string.contains("Idriss Ben Salah"))
        let mark = try #require(text.mark)
        #expect((text.string as NSString).substring(with: mark.ranges[0]).hasPrefix("Passage 3,"))
        #expect(scroll.contentView.bounds.minY == top)
    }

    @Test func voiceOverAndTheMenuNameTheVoiceOfThePassage() async throws {
        let (id, namer, text) = try await reader()
        let body = (text.string as NSString).range(of: "Passage 3,")
        text.setSelectedRange(NSRange(location: body.location, length: 0))

        let names = try #require(text.accessibilityCustomActions()).map(\.name)
        #expect(
            names == [
                localized("Play from \(Wording.spokenLength(30))"), localized("Name \(localized("Voice \(2)"))"),
                localized("Change the Voice of This Passage"),
            ])
        let point = try center(text.frame(of: body))
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: text.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(
            text.menu(for: event)?.items.filter { !$0.isSeparatorItem }.prefix(3).map(\.title) == [
                localized("Play from \(Wording.position(30))"), localized("Copy Passage"),
                "\(localized("Name \(localized("Voice \(2)"))"))…",
            ])

        let action = try #require(text.accessibilityCustomActions()?.last)
        #expect(action.handler?() == true)
        #expect(text.namedHead?.voice == .number(2))
        meetings.finishTyping()

        meetings.name(.number(2), of: id, as: "Idriss")
        refresh(text, id)
        #expect(text.accessibilityCustomActions()?.contains { $0.name == localized("Rename \("Idriss")") } == true)
        _ = namer
    }

    @Test func aSampleFarAwayDoesNotOfferToGoBackToPlayback() async throws {
        let (id, namer, text) = try await reader()
        let follower = TranscriptFollower(playback: playback, meeting: id)
        follower.reader = text
        namer.open(try #require(text.transcript?.heads.first))

        playback.playSample(350...356)
        follower.update()

        #expect(text.mark != nil)
        #expect(follower.away == nil)
        meetings.finishTyping()
    }

    @Test func theNamePanelLeadsToTheVoicesOfThePassageAndBack() async throws {
        let (_, namer, text) = try await reader()
        namer.open(try #require(text.transcript?.heads[3]))
        let draft = try #require(namer.openDraft)

        namer.showSpeakers(of: draft, byKeyboard: false)

        #expect(draft.isMoving)
        #expect(draft.speakers == [.number(1), .number(2)])
        #expect(draft.highlighted == nil)
        #expect(panels().first?.title == localized("This passage is by…"))
        namer.showName(of: draft)
        #expect(!draft.isMoving)
        namer.showSpeakers(of: draft, byKeyboard: true)
        #expect(draft.highlighted == 1)
        namer.showName(of: draft)
        #expect(panels().first?.title == localized("Name \(localized("Voice \(2)"))"))
        meetings.finishTyping()
    }

    @Test func pickingAVoiceGivesTheTurnClosesThePanelAndKeepsTheFocusThere() async throws {
        let (id, namer, text) = try await reader()
        let head = try #require(text.transcript?.heads[3])
        namer.open(head)
        let draft = try #require(namer.openDraft)
        draft.typed = "Lina"
        namer.showSpeakers(of: draft, byKeyboard: false)

        namer.give(draft, to: .number(1), byKeyboard: true)

        #expect(panels().isEmpty)
        #expect(namer.openDraft == nil)
        #expect(text.transcript?.passages[3].voice == .number(1))
        #expect(text.transcript?.passages[3].continues == true)
        #expect(meetings.text(of: id)?.names.isNamed(.number(2)) == false)
        #expect(window.firstResponder === text)
        #expect(text.selectedRange().location == text.transcript?.places[3].range.location)
    }

    @Test func aNameTypedBeforeChoosingAnotherVoiceIsNotKeptByAClickOutside() async throws {
        let (id, namer, text) = try await reader()
        namer.open(try #require(text.transcript?.heads[3]))
        let draft = try #require(namer.openDraft)
        draft.typed = "Lina"
        namer.showSpeakers(of: draft, byKeyboard: false)

        meetings.finishTyping()

        #expect(panels().isEmpty)
        #expect(meetings.text(of: id)?.names.isNamed(.number(2)) == false)
    }

    @Test func aRemovedPassageOffersNoVoiceToChange() async throws {
        let (id, _, text) = try await reader()
        meetings.give(5, of: id, to: .number(1))
        meetings.correct(6, of: id, to: "")
        refresh(text, id)
        let place = try #require(text.transcript?.places[6])
        #expect(text.transcript.map { $0.head(of: place) != nil } == true)
        #expect(place.isRemoved)
        text.setSelectedRange(NSRange(location: place.range.location + 1, length: 0))

        let names = text.accessibilityCustomActions()?.map(\.name) ?? []

        #expect(!names.contains(localized("Change the Voice of This Passage")))
    }

    @Test func aNewVoiceOpensItsNameAtOnce() async throws {
        let (_, namer, text) = try await reader()
        namer.open(try #require(text.transcript?.heads[3]), moving: true)
        let draft = try #require(namer.openDraft)
        #expect(draft.isMoving)

        namer.give(draft, to: nil, byKeyboard: false)

        #expect(panels().count == 1)
        let named = try #require(namer.openDraft)
        #expect(named.voice == .number(3))
        #expect(!named.isMoving)
        #expect(text.namedHead?.voice == .number(3))
        #expect(text.namedHead?.line.location == text.transcript?.places[3].range.location)
        meetings.finishTyping()
    }

    @Test func voiceOverChangesTheVoiceOfAPassage() async throws {
        let (_, namer, text) = try await reader()
        let place = try #require(text.transcript?.places[5])
        text.setSelectedRange(NSRange(location: place.body.location + 2, length: 0))

        let action = try #require(
            text.accessibilityCustomActions()?.first { $0.name == localized("Change the Voice of This Passage") })
        #expect(action.handler?() == true)

        #expect(namer.openDraft?.isMoving == true)
        #expect(namer.openDraft?.voice == .number(2))
        #expect(text.namedHead == text.transcript?.heads[5])
        meetings.finishTyping()
    }

    @Test func theMenuCommandNamesTheVoiceBeingPlayed() async throws {
        let (_, namer, text) = try await reader()
        playback.move(to: 52)

        namer.openAtPlayback()

        #expect(text.namedHead?.voice == .number(2))
        #expect(text.namedHead == text.transcript?.heads[5])
        meetings.finishTyping()
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct CorrectingInTheTextTests {
    private let stage: Stage
    private let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [], backing: .buffered, defer: true)

    private var meetings: MeetingsModel { stage.meetings }
    private var playback: PlaybackModel { stage.playback }

    init() throws {
        stage = try Stage()
        window.isReleasedWhenClosed = false
    }

    private func reader(_ given: [Segment]? = nil) async throws -> (UUID, Corrector, ReaderTextView) {
        let segments =
            given
            ?? (0..<12).map { index in
                let start = Double(index) * 10
                return Segment(
                    start: start, end: start + 6, speaker: "speaker_\(index % 2)",
                    text: "Passage \(index), on reprend le budget de la scène pour samedi.")
            }
        let id = try await stage.readMeeting(segments)
        let corrector = Corrector(meetings: meetings, playback: playback, meeting: id)
        let follower = TranscriptFollower(playback: playback, meeting: id)
        let host = NSHostingView(
            rootView: ReaderView(
                header: Color.clear.frame(height: 80), player: Color.clear, layout: meetings.text(of: id)?.layout,
                play: { playback.play(from: $0) }, follower: follower, corrector: corrector,
                canCorrect: meetings.canCorrect(id)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let text = try #require(textView(in: host))
        return (id, corrector, text)
    }

    private func textView(in view: NSView) -> ReaderTextView? {
        view as? ReaderTextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private func type(_ typed: String, in text: ReaderTextView) throws {
        let range = try #require(text.editedRange)
        text.insertText(typed, replacementRange: range)
    }

    @Test func returnKeepsTheTextMarksItAndSavesIt() async throws {
        let (id, corrector, text) = try await reader()
        playback.play()

        corrector.begin(at: 2)
        #expect(!playback.isPlaying)
        #expect(text.isEditable)
        #expect(!text.correctionBar.isHidden)
        #expect(meetings.isCorrecting)
        try type("Passage 2, on reprend le budget de la scène pour dimanche.", in: text)
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))

        #expect(text.editing == nil)
        #expect(!text.isEditable)
        #expect(text.correctionBar.isHidden)
        #expect(!meetings.isCorrecting)
        #expect(text.string == meetings.text(of: id)?.layout.text.string)
        #expect(text.string.contains("pour dimanche."))
        #expect(text.string.contains(TranscriptLayout.correctedWord))
        #expect(!playback.isPlaying)
        await meetings.diskWorkDone(for: id)
        let transcript = try #require(try await stage.store.transcript(for: id))
        let stored = await stage.store.edits(for: id, fitting: transcript)
        guard case .edits(let edits) = stored else {
            Issue.record("No edits")
            return
        }
        #expect(edits.segments.map(\.index) == [2])
    }

    @Test func voiceOverReachesTheButtonsOfTheCorrection() async throws {
        let (_, corrector, text) = try await reader()
        func bars() -> Int { text.accessibilityChildren()?.count { $0 as AnyObject === text.correctionBar } ?? 0 }
        #expect(bars() == 0)

        corrector.begin(at: 2)
        #expect(bars() == 1)

        corrector.finish(keeping: false)
        #expect(bars() == 0)
    }

    @Test func escapeGivesBackTheTextAsItWas() async throws {
        let (id, corrector, text) = try await reader()
        let before = text.string

        corrector.begin(at: 1)
        try type("Autre chose.", in: text)
        text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        #expect(text.editing == nil)
        #expect(text.string == before)
        #expect(meetings.text(of: id)?.layout.correctedCount == 0)
    }

    @Test func leavingTheTextKeepsWhatWasTyped() async throws {
        let (id, corrector, text) = try await reader()
        corrector.begin(at: 3)
        try type("Passage 3, corrigé en partant.", in: text)

        window.makeFirstResponder(nil)

        #expect(text.editing == nil)
        #expect(meetings.text(of: id)?.layout.passages[3].text == "Passage 3, corrigé en partant.")
    }

    @Test func openingAnotherMeetingKeepsWhatWasTyped() async throws {
        let (id, corrector, text) = try await reader()
        let other = try await stage.addMeeting("Autre")
        await meetings.load()
        corrector.begin(at: 4)
        try type("Passage 4, avant de changer de réunion.", in: text)

        meetings.open(other)

        #expect(text.editing == nil)
        await meetings.diskWorkDone(for: id)
        let transcript = try #require(try await stage.store.transcript(for: id))
        guard case .edits(let edits) = await stage.store.edits(for: id, fitting: transcript) else {
            Issue.record("No edits")
            return
        }
        #expect(edits.segments.map(\.index) == [4])
    }

    @Test func tabPlaysTheSentenceUnderTheCursorAndPlaysNoMore() async throws {
        let (_, corrector, text) = try await reader()
        corrector.begin(at: 5)

        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(playback.sample != nil)
        #expect(playback.position == 50)
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(playback.sample == nil)
        #expect(text.editing != nil)
    }

    @Test func copyingWhileTypingCopiesWhatWasTyped() async throws {
        let (_, corrector, text) = try await reader()
        corrector.begin(at: 2)
        try type("Passage 2, avec Mahaut.", in: text)

        meetings.copyTranscript(of: try #require(meetings.selectedID))

        #expect(text.editing == nil)
        #expect(meetings.pasteboard.string(forType: .string)?.contains("Passage 2, avec Mahaut.") == true)
    }

    @Test func closingTheWindowKeepsWhatWasTyped() async throws {
        let (id, corrector, text) = try await reader()
        corrector.begin(at: 6)
        try type("Passage 6, juste avant de fermer.", in: text)

        window.contentView = nil

        #expect(meetings.text(of: id)?.layout.passages[6].text == "Passage 6, juste avant de fermer.")
    }

    @Test func tabStillPlaysTheSentenceAfterWordsAddedBeforeIt() async throws {
        let (_, corrector, text) = try await reader([
            Segment(start: 0, end: 3, speaker: "a", text: "On commence par le budget de la scène."),
            Segment(start: 3, end: 6, speaker: "a", text: "Ensuite le camion."),
            Segment(start: 20, end: 22, speaker: "b", text: "Oui."),
        ])
        corrector.begin(at: 0)
        let body = try #require(text.editedRange)
        text.insertText("Alors, très vite, ", replacementRange: NSRange(location: body.location, length: 0))
        text.setSelectedRange(NSRange(location: body.location + 45, length: 0))

        text.doCommand(by: #selector(NSResponder.insertTab(_:)))

        #expect(playback.position == 0)
    }

    @Test func startingToCorrectAVisiblePassageDoesNotScroll() async throws {
        let (_, corrector, text) = try await reader()
        let scroll = try #require(text.enclosingScrollView)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 120))
        scroll.reflectScrolledClipView(scroll.contentView)
        let top = scroll.contentView.bounds.minY
        let shown = text.visibleRect
        let layout = try #require(text.transcript)
        let place = try #require(
            layout.places.indices.first { index in
                text.frame(of: layout.places[index].body).map { $0.minY > shown.minY + 40 && $0.maxY < shown.midY }
                    == true
            })

        corrector.begin(at: place, selecting: NSRange(location: layout.places[place].body.location, length: 7))

        #expect(scroll.contentView.bounds.minY == top)
    }

    @Test func theContextMenuOffersToCorrectEvenWithoutAudio() async throws {
        let (_, _, text) = try await reader()
        text.play = nil
        let body = try #require(text.transcript?.places[3].body)
        let frame = try #require(text.frame(of: body))
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: text.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))

        let titles = text.menu(for: event)?.items.map(\.title) ?? []

        #expect(titles.prefix(2) == [localized("Correct"), localized("Copy Passage")])
    }

    @Test func commandEStartsAtThePassageBeingPlayed() async throws {
        let (_, corrector, text) = try await reader()
        playback.move(to: 72)

        corrector.correctAtPlayback()

        #expect(text.editing?.place == 7)
        #expect(text.selectedRange().location == text.transcript?.places[7].body.upperBound)
    }

    @Test func aDoubleClickOnlyCorrectsInsideTheText() async throws {
        let (_, _, text) = try await reader()
        let layout = try #require(text.transcript)
        let body = layout.places[2].body
        let word = (text.string as NSString).range(of: "budget", options: [], range: body)
        let inside = try #require(text.frame(of: word))
        let head = try #require(text.frame(of: layout.heads[2].line))

        let found = text.correctable(at: CGPoint(x: inside.midX, y: inside.midY))
        #expect(found?.0 == 2)
        #expect(found?.1 == word)
        #expect(text.correctable(at: CGPoint(x: head.midX, y: head.midY)) == nil)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct EngineTextTests {
    private let stage: Stage
    private let kept = Kept()

    final class Kept {
        var namer: VoiceNamer?
    }
    private let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [], backing: .buffered, defer: true)

    private var meetings: MeetingsModel { stage.meetings }
    private var playback: PlaybackModel { stage.playback }

    init() throws {
        stage = try Stage()
        window.isReleasedWhenClosed = false
    }

    private static let engineText = "on reprend le budget de la scène pour samedi."

    private func reader(canCorrect: Bool = true) async throws -> (UUID, Corrector, ReaderTextView) {
        let segments = (0..<12).map { index in
            let start = Double(index) * 10
            return Segment(
                start: start, end: start + 6, speaker: "speaker_\(index / 2 % 2)",
                text: "Passage \(index), \(Self.engineText)")
        }
        let id = try await stage.readMeeting(segments)
        let corrector = Corrector(meetings: meetings, playback: playback, meeting: id)
        let namer = VoiceNamer(meetings: meetings, playback: playback, meeting: id)
        kept.namer = namer
        let follower = TranscriptFollower(playback: playback, meeting: id)
        let screen = try #require(NSScreen.main).visibleFrame
        window.setFrame(CGRect(x: screen.minX + 40, y: screen.minY + 100, width: 700, height: 500), display: false)
        let host = NSHostingView(
            rootView: ReaderView(
                header: Color.clear.frame(height: 80), player: Color.clear, layout: meetings.text(of: id)?.layout,
                play: { playback.play(from: $0) }, follower: follower, namer: namer, canName: meetings.canName(id),
                corrector: corrector, canCorrect: canCorrect && meetings.canCorrect(id)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let text = try #require(textView(in: host))
        return (id, corrector, text)
    }

    private func textView(in view: NSView) -> ReaderTextView? {
        view as? ReaderTextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private func onScreen(_ range: NSRange, in text: ReaderTextView) throws -> CGRect {
        let frame = try #require(text.frame(of: range))
        return try #require(text.window).convertToScreen(text.convert(frame, to: nil))
    }

    private func corrected(_ places: [Int], of id: UUID, in text: ReaderTextView) {
        for place in places { meetings.correct(place, of: id, to: "Passage \(place), corrigé à la main.") }
        text.show(meetings.text(of: id)?.layout)
    }

    private func panels() -> [NSWindow] {
        window.childWindows?.filter { $0 is ReaderPanel } ?? []
    }

    private func center(_ rect: CGRect?) throws -> CGPoint {
        let rect = try #require(rect)
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    private func clickMark(at point: CGPoint, in text: ReaderTextView) throws {
        try #require(text.correctedMark(at: point) != nil)
        text.mouseDown(
            with: try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: text.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }

    @Test func theMarkSitsAfterTheTimeOrAtTheEndOfAParagraphThatContinues() async throws {
        let (id, _, text) = try await reader()
        corrected([2, 3], of: id, in: text)
        let layout = try #require(text.transcript)
        let shown = layout.text.string as NSString

        #expect(layout.places[2].mark.upperBound < layout.places[2].body.location)
        #expect(layout.places[3].mark.location > layout.places[3].body.upperBound)
        for place in [2, 3] {
            #expect(shown.substring(with: layout.places[place].mark) == TranscriptLayout.correctedWord)
        }
        #expect(layout.places.indices.filter { layout.places[$0].mark.length > 0 } == [2, 3])

        meetings.name(.number(2), of: id, as: "Bérénice-Apolline")
        let renamed = try #require(meetings.text(of: id)?.layout)
        let renamedText = renamed.text.string as NSString
        for place in [2, 3] {
            #expect(renamedText.substring(with: renamed.places[place].mark) == TranscriptLayout.correctedWord)
        }
    }

    @Test func clickingTheMarkOpensTheEngineTextAndLightsTheMark() async throws {
        let (id, corrector, text) = try await reader()
        corrected([3], of: id, in: text)
        let layout = try #require(text.transcript)
        let mark = try #require(text.frame(of: layout.places[3].mark))

        #expect(text.correctedMark(at: CGPoint(x: mark.midX, y: mark.midY))?.place == 3)
        #expect(text.correctedMark(at: CGPoint(x: mark.maxX + 30, y: mark.midY)) == nil)
        #expect(text.correctedMark(at: try center(text.frame(of: layout.places[2].body))) == nil)
        #expect(text.correctedMark(at: try center(text.frame(of: layout.places[3].body))) == nil)
        #expect(text.correctedMark(at: try center(text.frame(of: NSRange(location: 0, length: 1)))) == nil)

        try clickMark(at: CGPoint(x: mark.midX, y: mark.midY), in: text)

        #expect(panels().count == 1)
        try await wait { (panels().first?.frame.height ?? 0) > 60 }
        #expect(corrector.showsEngineText)
        #expect(text.engineTextPlace == 3)
        #expect(text.drawing.lit == layout.places[3].mark)
        #expect(text.drawing.isLitOpen)
        #expect(text.isBusy)
        #expect(try ink(of: layout.places[3].mark, in: text) == NSColor(resource: .text))
        #expect(meetings.text(of: id)?.engineText(of: 3) == "Passage 3, \(Self.engineText)")
        meetings.finishTyping()
        #expect(panels().isEmpty)
        #expect(text.engineTextPlace == nil)
        #expect(text.drawing.lit == nil)
        #expect(try ink(of: layout.places[3].mark, in: text) == nil)
        #expect(meetings.endTyping == nil)
    }

    private func ink(of range: NSRange, in text: ReaderTextView) throws -> NSColor? {
        let manager = try #require(text.textLayoutManager)
        let mark = try #require(text.textRange(range))
        var color: NSColor?
        manager.enumerateRenderingAttributes(from: mark.location, reverse: false) { _, attributes, found in
            if found.contains(mark.location) { color = attributes[.foregroundColor] as? NSColor }
            return false
        }
        return color
    }

    private func press(_ characters: String, keyCode: UInt16, in panel: NSWindow) throws {
        panel.sendEvent(
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                    keyCode: keyCode)))
    }

    @Test func escapeClosesThePanelAndGivesThePassageTheFocus() async throws {
        let (id, corrector, text) = try await reader()
        corrected([5], of: id, in: text)

        corrector.showEngineText(at: 5)
        try press("\u{1B}", keyCode: 53, in: try #require(panels().first))

        #expect(panels().isEmpty)
        #expect(window.firstResponder === text)
        #expect(text.selectedRange().location == text.transcript?.places[5].range.location)
    }

    @Test func restoringPutsTheEngineTextBackAndClosesThePanel() async throws {
        let (id, corrector, text) = try await reader()
        corrected([5], of: id, in: text)
        corrector.showEngineText(at: 5)

        try press("\r", keyCode: 36, in: try #require(panels().first))

        #expect(panels().isEmpty)
        #expect(text.string.contains("Passage 5, \(Self.engineText)"))
        #expect(text.transcript?.places[5].isCorrected == false)
        #expect(!text.string.contains(TranscriptLayout.correctedWord))
        #expect(text.string == meetings.text(of: id)?.layout.text.string)
    }

    @Test func aNewTextClosesThePanel() async throws {
        let (id, corrector, text) = try await reader()
        corrected([5, 7], of: id, in: text)
        corrector.showEngineText(at: 5)

        meetings.correct(7, of: id, to: "Passage 7, encore autre chose.")
        text.show(meetings.text(of: id)?.layout)

        #expect(panels().isEmpty)
        #expect(!corrector.showsEngineText)
    }

    @Test func onlyACorrectedPassageOpensThePanel() async throws {
        let (id, corrector, text) = try await reader()
        corrected([5], of: id, in: text)
        meetings.correct(6, of: id, to: "")
        text.show(meetings.text(of: id)?.layout)

        corrector.showEngineText(at: 4)
        corrector.showEngineText(at: 6)
        corrector.showEngineText(at: 40)

        #expect(panels().isEmpty)
    }

    @Test func theMenuOpensThePassageReadOrTheNextCorrectedOne() async throws {
        let (id, corrector, text) = try await reader()
        corrected([3, 8], of: id, in: text)

        playback.move(to: 32)
        corrector.showEngineTextAtPlayback()
        #expect(text.engineTextPlace == 3)
        playback.move(to: 52)
        corrector.showEngineTextAtPlayback()
        #expect(text.engineTextPlace == 8)
        #expect(panels().count == 1)
        playback.move(to: 112)
        corrector.showEngineTextAtPlayback()
        #expect(text.engineTextPlace == 8)
        #expect(meetings.text(of: id)?.layout.hasCorrectedPlaces == true)
    }

    @Test func voiceOverOffersTheEngineTextOnlyOnACorrectedPassage() async throws {
        let (id, corrector, text) = try await reader()
        corrected([3], of: id, in: text)
        let layout = try #require(text.transcript)

        text.setSelectedRange(NSRange(location: layout.places[2].body.location, length: 0))
        #expect(text.accessibilityCustomActions()?.contains { $0.name == localized("See the Engine’s Text") } == false)
        text.setSelectedRange(NSRange(location: layout.places[3].body.location, length: 0))
        let action = try #require(
            text.accessibilityCustomActions()?.first { $0.name == localized("See the Engine’s Text") })
        #expect(action.handler?() == true)
        #expect(corrector.showsEngineText)
        #expect(text.engineTextPlace == 3)
        corrector.closeEngineText()
    }

    @Test func aPanelNearTheRightEdgeStaysInsideItsWindow() throws {
        let screen = try #require(NSScreen.main).visibleFrame
        window.setFrame(CGRect(x: screen.minX + 40, y: screen.minY + 200, width: 700, height: 500), display: false)
        let anchor = CGRect(x: window.frame.maxX - 30, y: window.frame.midY, width: 40, height: 16)
        let session = PanelSession(
            label: "", takesTyping: false, anchor: anchor, floor: window.frame.minY, parent: window
        ) { _, _ in }
        session.setContent(Color.clear.frame(width: ReaderSize.panel, height: 80))
        session.begin()
        session.fit(80)
        defer { session.end(keeping: true) }

        let panel = try #require(panels().first)
        #expect(panel.frame.width == ReaderSize.panel)
        #expect(panel.frame.maxX <= window.frame.maxX)
        #expect(panel.frame.minX >= window.frame.minX)
    }

    @Test func thePanelOpensBesideTheParagraphWithoutCoveringIt() async throws {
        let (id, corrector, text) = try await reader()
        corrected([2, 3, 11], of: id, in: text)

        for place in [2, 3, 11] {
            corrector.showEngineText(at: place)
            let panel = try #require(panels().first)
            try await wait { panel.frame.height > 60 }
            let layout = try #require(text.transcript)
            let paragraph = try onScreen(layout.places[place].range, in: text)
            #expect(!panel.frame.intersects(paragraph.insetBy(dx: 0, dy: 1)))
            #expect(panel.frame.maxX <= (text.columnEdge ?? 0) + 0.5)
            #expect(try shown(in: text).contains(try #require(text.frame(of: layout.places[place].range))))
            corrector.closeEngineText()
        }
    }

    private func shown(in text: ReaderTextView) throws -> CGRect {
        let scrollView = try #require(text.enclosingScrollView)
        var shown = scrollView.contentView.bounds
        shown.size.height -= scrollView.contentInsets.bottom
        return shown.insetBy(dx: -1, dy: -1)
    }

    private func transcribingAgain(_ id: UUID) throws -> String {
        let host = "\(UUID().uuidString.lowercased()).test"
        let account = Account(name: "Service", baseURL: URL(string: "https://\(host)/v1") ?? URL(filePath: "/"))
        meetings.engines.add(
            Engine(name: "Mini", accountID: account.id, model: "voxtral"), account: account, key: "key", testing: false)
        StubProtocol.hold(host: host)
        let navigation = AppNavigation()
        meetings.retranscribe(id, navigation: navigation)
        navigation.finishDialog()
        meetings.loseNames(of: id)
        return host
    }

    private func height(of engine: String, canRestore: Bool, note: String?) -> CGFloat {
        NSHostingView(
            rootView: EngineTextView(
                engine: "Mini", text: engine, canRestore: canRestore, note: note, restore: {}, resized: { _ in })
        ).fittingSize.height
    }

    @Test func duringATranscriptionThePanelSaysWhyItCannotRestore() async throws {
        let (id, corrector, text) = try await reader()
        corrected([5], of: id, in: text)
        let engine = try #require(meetings.text(of: id)?.engineText(of: 5))
        let host = try transcribingAgain(id)
        defer { StubProtocol.release(host: host) }
        #expect(meetings.jobs[id] != nil)

        corrector.showEngineText(at: 5)
        let panel = try #require(panels().first)
        try await wait { panel.frame.height > 60 }
        let withNote = height(of: engine, canRestore: false, note: EngineTextView.duringTranscription)
        #expect(abs(panel.frame.height - withNote) < 1)
        try press("\r", keyCode: 36, in: panel)
        #expect(panels().count == 1)
        #expect(text.transcript?.places[5].isCorrected == true)
        corrector.closeEngineText()
        meetings.cancel(id)
        try await wait { meetings.jobs.isEmpty }

        corrector.showEngineText(at: 5)
        let open = try #require(panels().first)
        try await wait { open.frame.height > 60 }
        #expect(abs(open.frame.height - height(of: engine, canRestore: true, note: nil)) < 1)
    }

    @Test func theMarkOpensTheEngineTextEvenWhenCorrectingIsOff() async throws {
        let (id, corrector, text) = try await reader(canCorrect: false)
        meetings.correct(3, of: id, to: "Passage 3, corrigé à la main.")
        text.show(meetings.text(of: id)?.layout)
        let layout = try #require(text.transcript)

        try clickMark(at: try center(text.frame(of: layout.places[3].mark)), in: text)

        #expect(corrector.showsEngineText)
        corrector.closeEngineText()
        text.setSelectedRange(NSRange(location: layout.places[3].body.location, length: 0))
        #expect(text.accessibilityCustomActions()?.map(\.name).contains(localized("See the Engine’s Text")) == true)
        #expect(text.accessibilityCustomActions()?.map(\.name).contains(localized("Correct")) == false)
    }

    @Test func commandEAndShiftCommandEFollowTheOpenPanel() async throws {
        let (id, corrector, text) = try await reader()
        corrected([7], of: id, in: text)
        playback.move(to: 0)

        corrector.showEngineText(at: 7)
        corrector.correctAtPlayback()
        #expect(text.editing?.place == 7)
        meetings.finishTyping()

        corrector.showEngineText(at: 7)
        try #require(kept.namer).openAtPlayback()
        let layout = try #require(text.transcript)
        #expect(text.namedHead == layout.head(of: layout.places[7]))
        meetings.finishTyping()
    }

    @Test func aReaderBehindTheModelShowsTheNewTextAndOpens() async throws {
        let (id, corrector, text) = try await reader()
        meetings.correct(5, of: id, to: "Passage 5, corrigé à la main.")

        corrector.showEngineText(at: 5)

        #expect(corrector.showsEngineText)
        #expect(text.string.contains("Passage 5, corrigé à la main."))
        corrector.closeEngineText()
    }

    @Test func closingTheReaderClosesThePanel() async throws {
        let (id, corrector, text) = try await reader()
        corrected([5], of: id, in: text)
        corrector.showEngineText(at: 5)

        corrector.close()

        #expect(panels().isEmpty)
        #expect(!corrector.showsEngineText)
    }

    @Test func restoringATextFromAnOlderTranscriptDoesNothing() async throws {
        let (id, corrector, text) = try await reader()
        corrected([5], of: id, in: text)

        corrector.restoreEngineText(5, madeOn: .distantPast)

        #expect(text.transcript?.places[5].isCorrected == true)
        #expect(meetings.text(of: id)?.layout.places[5].isCorrected == true)
    }

    @Test func aClickOnTheOpenMarkClosesThePanelAndGoesNoFurther() throws {
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let anchor = CGRect(x: window.frame.minX + 100, y: window.frame.midY, width: 40, height: 16)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        for isOnMark in [true, false] {
            let session = PanelSession(
                label: "", takesTyping: false, anchor: anchor, floor: window.frame.minY, parent: window
            ) { _, _ in }
            session.closeOnClick { _ in isOnMark }
            session.begin()

            #expect((session.handle(click) == nil) == isOnMark)
            #expect(panels().isEmpty)
        }
    }

    @Test func closingFromThePanelClosesItsWindow() throws {
        let titled = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        titled.isReleasedWhenClosed = false
        titled.orderFront(nil)
        let panel = ReaderPanel(label: "", takesTyping: false)
        titled.addChildWindow(panel, ordered: .above)

        panel.performClose(nil)

        #expect(!titled.isVisible)
    }

    @Test func aTallPanelStaysBelowTheTopOfItsWindow() throws {
        let screen = try #require(NSScreen.main).visibleFrame
        window.setFrame(CGRect(x: screen.minX + 40, y: screen.minY + 100, width: 700, height: 500), display: false)
        let anchor = CGRect(x: window.frame.minX + 100, y: window.frame.minY + 60, width: 40, height: 16)
        let session = PanelSession(
            label: "", takesTyping: false, anchor: anchor, floor: window.frame.minY, parent: window
        ) { _, _ in }
        session.setContent(Color.clear.frame(width: ReaderSize.panel, height: 600))
        session.begin()
        session.fit(600)
        defer { session.end(keeping: true) }

        let panel = try #require(panels().first)
        #expect(panel.frame.height > 300)
        #expect(panel.frame.maxY <= window.convertToScreen(window.contentLayoutRect).maxY)
    }

    @Test func aLongEngineTextScrollsInsideThePanel() {
        #expect(!EngineTextView.isLong("Passage 3, \(Self.engineText)"))
        #expect(EngineTextView.isLong(String(repeating: "\(Self.engineText) ", count: 60)))
    }
}
