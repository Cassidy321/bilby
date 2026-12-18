import AVFoundation
import BilbyCore
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyStorage

@Suite(.serialized, .timeLimit(.minutes(5)), .scratch)
struct ImportedAudioTests {
    private struct Import {
        let shownFirst: TimeInterval
        let saved: TimeInterval
        let kept: TimeInterval
    }

    private func importing(_ file: URL) async throws -> Import {
        let store = MeetingStore(root: Scratch.folder.appending(path: "import"))
        let measured = OSAllocatedUnfairLock(initialState: TimeInterval(0))
        let meeting = try await MeetingImporter(store: store).importAudio(
            from: file, into: MeetingImporter.meeting(for: file),
            measured: { meeting in measured.withLock { $0 = meeting.duration } })
        let audio = try Playback(store.audioURL(for: meeting.id))
        let saved = try #require(try await store.meetings().first { $0.id == meeting.id })
        return Import(
            shownFirst: measured.withLock { $0 }, saved: saved.duration,
            kept: Double(audio.samples.count) / Double(Playback.rate))
    }

    private func writeAAC(_ samples: [Float], to url: URL) throws {
        let file = try AVAudioFile(
            forWriting: url,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        try #require(buffer.floatChannelData)[0].update(from: samples, count: samples.count)
        try file.write(from: buffer)
    }

    @Test(arguments: [true, false])
    func anAACFileWithoutItsLengthIsKeptWhole(startsLoud: Bool) async throws {
        let file = TestAudio.temporaryURL("call.aac")
        try writeAAC(Sound.speech(seconds: 40, seed: 1, spoken: startsLoud ? 0..<10 : 30..<40, rate: 44_100), to: file)

        let imported = try await importing(file)

        #expect(abs(imported.shownFirst - 40) < 0.1)
        #expect(abs(imported.saved - 40) < 0.1)
        #expect(abs(imported.kept - 40) < 0.1)
    }

    @Test(arguments: [true, false])
    func anMP3FileWithoutItsLengthIsKeptWhole(startsLarge: Bool) async throws {
        let file = TestAudio.temporaryURL("call.mp3")
        let parts = [SilentMP3.frames(seconds: 5, of: .large), SilentMP3.frames(seconds: 15, of: .small)]
        try Data((startsLarge ? parts : parts.reversed()).joined()).write(to: file)

        let imported = try await importing(file)

        #expect(abs(imported.shownFirst - 20) < 0.1)
        #expect(abs(imported.saved - 20) < 0.1)
        #expect(abs(imported.kept - 20) < 0.1)
    }

    @Test func aFileCutShortIsSavedWithTheLengthItHas() async throws {
        let file = TestAudio.temporaryURL("cut-download.mp3")
        let audio = SilentMP3.header(announcing: 40) + SilentMP3.frames(seconds: 20, of: .small)
        try Data(audio).write(to: file)

        let imported = try await importing(file)

        #expect(abs(imported.kept - 20) < 0.1)
        #expect(abs(imported.saved - imported.kept) < 0.1)
    }

    @Test(arguments: [0..<100, 20_000..<20_777])
    func aDamagedAACFileLosesOnlyItsDamage(missing: Range<Int>) async throws {
        let file = TestAudio.temporaryURL("damaged.aac")
        try writeAAC(Sound.speech(seconds: 40, seed: 1, spoken: 0..<10, rate: 44_100), to: file)
        var bytes = try Data(contentsOf: file)
        bytes.removeSubrange(missing)
        try bytes.write(to: file)

        let imported = try await importing(file)

        #expect(abs(imported.kept - 40) < 0.5)
        #expect(abs(imported.saved - imported.kept) < 0.1)
    }

    @Test func joinedMP3FilesAreKeptWhole() async throws {
        let file = TestAudio.temporaryURL("joined.mp3")
        let part = SilentMP3.header(announcing: 10) + SilentMP3.frames(seconds: 10, of: .small)
        try Data(part + part).write(to: file)

        let imported = try await importing(file)

        #expect(abs(imported.kept - 20) < 0.1)
        #expect(abs(imported.saved - imported.kept) < 0.1)
    }
}

private enum SilentMP3 {
    enum Frame: UInt8 {
        case small = 0x10
        case large = 0xE0

        var length: Int { self == .small ? 104 : 1_044 }
    }

    private static func frame(_ frame: Frame) -> [UInt8] {
        [0xFF, 0xFB, frame.rawValue, 0xC0] + [UInt8](repeating: 0, count: frame.length - 4)
    }

    private static func count(seconds: Double) -> Int {
        Int((seconds * 44_100 / 1_152).rounded())
    }

    static func frames(seconds: Double, of size: Frame) -> [UInt8] {
        (0..<count(seconds: seconds)).flatMap { _ in frame(size) }
    }

    static func header(announcing seconds: Double) -> [UInt8] {
        let count = UInt32(count(seconds: seconds))
        let field = Array("Xing".utf8) + [0, 0, 0, 1] + withUnsafeBytes(of: count.bigEndian, Array.init)
        var header = frame(.small)
        header.replaceSubrange(21..<21 + field.count, with: field)
        return header
    }
}
