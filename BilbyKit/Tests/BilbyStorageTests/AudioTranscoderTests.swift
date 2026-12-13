import AVFoundation
import BilbyCore
import BilbyTestSupport
import Foundation
import Testing
import os

@testable import BilbyStorage

@Suite(.serialized, .timeLimit(.minutes(1)))
struct AudioTranscoderTests {
    private func source() throws -> URL {
        let url = TestAudio.temporaryURL("source.wav")
        try TestAudio.tonesWithSilence(at: url, parts: [(3, true), (1, false), (3, true)])
        return url
    }

    @Test func uploadFormatIsMonoSixteenKilohertzAAC() async throws {
        let destination = TestAudio.temporaryURL("upload.m4a")

        let duration = try await AudioTranscoder.transcode(try source(), to: destination, format: .upload)

        let file = try AVAudioFile(forReading: destination)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.sampleRate == 16_000)
        #expect(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
        #expect(abs(duration - 7) < 0.05)
        #expect(abs(Double(file.length) / file.fileFormat.sampleRate - 7) < 0.1)
    }

    @Test func playbackFormatKeepsCDSampleRate() async throws {
        let destination = TestAudio.temporaryURL("audio.m4a")
        _ = try await AudioTranscoder.transcode(try source(), to: destination, format: .playback)

        let file = try AVAudioFile(forReading: destination)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.sampleRate == 44_100)
    }

    @Test func transcodesOnlyTheRequestedRange() async throws {
        let destination = TestAudio.temporaryURL("chunk.m4a")

        let duration = try await AudioTranscoder.transcode(
            try source(), to: destination, format: .upload, range: 2...5)

        #expect(abs(duration - 3) < 0.05)
        let file = try AVAudioFile(forReading: destination)
        #expect(abs(Double(file.length) / file.fileFormat.sampleRate - 3) < 0.1)
    }

    @Test func aRangeOutsideTheAudioFailsInsteadOfCrashing() async throws {
        await #expect(throws: AudioTranscoderError.self) {
            _ = try await AudioTranscoder.transcode(
                try source(), to: TestAudio.temporaryURL("out.m4a"), format: .upload, range: 10...12)
        }
    }

    @Test func reportsProgressUpToTheEnd() async throws {
        let reported = OSAllocatedUnfairLock(initialState: [Double]())
        _ = try await AudioTranscoder.transcode(
            try source(), to: TestAudio.temporaryURL("p.m4a"), format: .upload
        ) { value in reported.withLock { $0.append(value) } }

        let values = reported.withLock { $0 }
        #expect(values.last == 1)
        #expect(values == values.sorted())
    }

    @Test func refusesAFileWithoutAudio() async throws {
        let text = TestAudio.temporaryURL("notes.txt")
        try Data("pas de son".utf8).write(to: text)

        await #expect(throws: (any Error).self) {
            _ = try await AudioTranscoder.transcode(text, to: TestAudio.temporaryURL("x.m4a"), format: .upload)
        }
    }

    @Test func cancellingRemovesThePartialFile() async throws {
        let long = TestAudio.temporaryURL("long.wav")
        try TestAudio.tonesWithSilence(at: long, parts: [(120, true)])
        let destination = TestAudio.temporaryURL("cancelled.m4a")

        let task = Task { try await AudioTranscoder.transcode(long, to: destination, format: .upload) }
        task.cancel()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func aCancelledConversionKeepsThePreviousFile() async throws {
        let destination = TestAudio.temporaryURL("audio.m4a")
        _ = try await AudioTranscoder.transcode(try source(), to: destination, format: .playback)
        let before = try Data(contentsOf: destination)
        let long = TestAudio.temporaryURL("long.wav")
        try TestAudio.tonesWithSilence(at: long, parts: [(120, true)])

        let task = Task { try await AudioTranscoder.transcode(long, to: destination, format: .playback) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }

        #expect(try Data(contentsOf: destination) == before)
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: destination.deletingLastPathComponent().path)
        #expect(leftovers == ["audio.m4a"])
    }

    @Test func aFailedImportRemovesTheMeeting() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bilby-import-\(UUID().uuidString)")
        let store = MeetingStore(root: root)
        let importer = MeetingImporter(store: store)
        let silentVideo = TestAudio.temporaryURL("no-sound.txt")
        try Data("pas de son".utf8).write(to: silentVideo)

        let created = MeetingImporter.meeting(for: silentVideo)
        await #expect(throws: (any Error).self) {
            _ = try await importer.importAudio(from: silentVideo, into: created)
        }

        #expect(try await store.meetings().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: created.id).path))
    }

    @Test func leftoversOfAnInterruptedImportAreDiscarded() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bilby-import-\(UUID().uuidString)")
        let store = MeetingStore(root: root)
        let importer = MeetingImporter(store: store)
        let file = TestAudio.temporaryURL("ok.wav")
        try TestAudio.tonesWithSilence(at: file, parts: [(1, true)])
        let finished = try await importer.importAudio(from: file, into: MeetingImporter.meeting(for: file))
        let interrupted = MeetingImporter.meeting(for: file)
        try await store.create(interrupted)

        let discarded = try await store.discardIncompleteImports()

        #expect(discarded == [interrupted.id])
        #expect(try await store.meetings().map(\.id) == [finished.id])
    }

    @Test func moreConversionsThanCoresAllFinish() async throws {
        let source = try source()
        let count = ProcessInfo.processInfo.activeProcessorCount + 2

        let durations = try await withThrowingTaskGroup(of: TimeInterval.self) { group in
            for index in 0..<count {
                group.addTask(priority: .utility) {
                    try await AudioTranscoder.transcode(
                        source, to: TestAudio.temporaryURL("parallel-\(index).m4a"), format: .playback)
                }
            }
            return try await group.reduce(into: [TimeInterval]()) { $0.append($1) }
        }

        #expect(durations.count == count)
    }

    @Test func findsTheSilenceNearAPoint() async throws {
        let point = try await AudioAnalysis.quietestPoint(in: try source(), around: 4.2, within: 1.5)

        #expect(point > 3.0 && point < 4.0)
    }

    @Test func importerCreatesTheMeetingThenItsAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bilby-import-\(UUID().uuidString)")
        let store = MeetingStore(root: root)
        let importer = MeetingImporter(store: store)
        let file = TestAudio.temporaryURL("entretien-lina-designer.wav")
        try TestAudio.tonesWithSilence(at: file, parts: [(2, true)])

        let created = MeetingImporter.meeting(for: file)
        #expect(created.title == "Entretien lina designer")
        #expect(created.transcription.state == TranscriptionStatus.State.none)

        let measured = OSAllocatedUnfairLock(initialState: [String]())
        let imported = try await importer.importAudio(
            from: file, into: created,
            measured: { meeting in measured.withLock { $0.append("\(Int(meeting.duration.rounded())) s") } },
            progress: { _ in measured.withLock { if $0.last != "progress" { $0.append("progress") } } })
        #expect(measured.withLock { $0 } == ["2 s", "progress"])
        #expect(imported.origin.fileSize ?? 0 > 100_000)
        #expect(abs(imported.duration - 2) < 0.05)
        #expect(FileManager.default.fileExists(atPath: store.audioURL(for: created.id).path))
        #expect(try await store.meetings() == [imported])
    }

    @Test func aCancelledImportLeavesNothing() async throws {
        let store = MeetingStore(
            root: FileManager.default.temporaryDirectory.appending(path: "bilby-import-\(UUID().uuidString)"))
        let file = TestAudio.temporaryURL("long.wav")
        try TestAudio.tonesWithSilence(at: file, parts: [(120, true)])
        let meeting = MeetingImporter.meeting(for: file)

        let task = Task { try await MeetingImporter(store: store).importAudio(from: file, into: meeting) }
        task.cancel()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: meeting.id).path))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func importFailuresAreTold() {
        #expect(ImportFailure(AudioTranscoderError.noAudioTrack) == .noSound)
        #expect(ImportFailure(AudioTranscoderError.unreadable("")) == .unreadable)
        #expect(ImportFailure(AudioTranscoderError.unwritable("")) == .notSaved)
        #expect(ImportFailure(CocoaError(.fileWriteOutOfSpace)) == .notSaved)
        #expect(ImportFailure(AVError(.diskFull)) == .notSaved)
        #expect(ImportFailure(AVError(.fileFormatNotRecognized)) == .unreadable)
    }
}
