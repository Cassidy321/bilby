import AppKit
import BilbyCore
import BilbyEngines
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyStorage
@testable import BilbyUI

@MainActor
private final class FakePlayer: AudioPlayback {
    enum Call: Equatable {
        case load(String)
        case play(TimeInterval, Double)
        case rate(Double)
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
        ) { _, _ in }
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

    @Test func theSpeedChangesAtOnceAndIsKeptForTheNextMeeting() async throws {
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
        #expect(PlaybackModel(meetings: meetings, player: FakePlayer()).rate == 1.5)
    }

    @Test func anUnknownKeptSpeedIsIgnored() throws {
        let defaults = try Scratch.defaults()
        let memory = PlaybackMemory(defaults: defaults)
        #expect(memory.rate == 1)
        defaults.set(7.0, forKey: PlaybackMemory.rateKey)
        #expect(memory.rate == 1)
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

    @Test func erasingAMeetingForgetsItsPlaceButDeletingDoesNot() async throws {
        let id = try await stage.oneMeeting()
        playback.toggle()
        player.position = 50
        meetings.moveToTrash(id)
        playback.open(meetings.playable)
        #expect(meetings.playbackMemory.position(of: id) == 50)

        meetings.show(.recentlyDeleted)
        playback.open(meetings.playable)
        try await wait { playback.audio == .ready }
        playback.toggle()
        player.position = 60
        meetings.erase([id])
        playback.open(meetings.playable)
        #expect(!player.isSounding)
        #expect(meetings.playbackMemory.position(of: id) == 0)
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
        let length = try await real.load(sound)
        #expect(abs(length - 1) < 0.1)
        #expect(real.position == 0)
        real.unload()

        let damaged = Scratch.folder.appending(path: "damaged.m4a")
        try Data(repeating: 7, count: 5_000).write(to: damaged)
        await #expect(throws: (any Error).self) { _ = try await real.load(damaged) }
        await #expect(throws: (any Error).self) {
            _ = try await real.load(Scratch.folder.appending(path: "absent.m4a"))
        }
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
        let names = [2, 7, 8.5, 12, 20].map { text.passage(at: $0)?.voiceName }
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
        for key in [Self.space, Self.back, Self.forward] { #expect(try press(key)) }
        #expect(window.received == [Self.space, Self.back, Self.forward])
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
