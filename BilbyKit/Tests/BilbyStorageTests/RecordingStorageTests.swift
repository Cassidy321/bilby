import BilbyCore
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyStorage

@Suite(.scratch)
struct RecordingStorageTests {
    private let root = Scratch.folder.appending(path: "Meetings")
    private let store: MeetingStore
    private let startedAt = Date(timeIntervalSince1970: 1_797_244_927)

    init() {
        store = MeetingStore(root: root)
    }

    private func create(_ recording: Recording, id: UUID = UUID()) async throws -> Meeting {
        let meeting = Meeting.recorded(recording, title: "Appel", id: id)
        try await store.create(meeting, recording: recording)
        return meeting
    }

    private func files(of id: UUID) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.folder(for: id).path).sorted()
    }

    @Test func aRecordedMeetingIsListedAsSoonAsItIsCreated() async throws {
        let meeting = try await create(Recording(startedAt: startedAt))

        let listed = try #require(try await store.meetings().first)
        #expect(listed == meeting)
        #expect(listed.origin.kind == .recorded)
        #expect(listed.transcription.state == .none)
        #expect(listed.createdAt == startedAt)
        #expect(try files(of: meeting.id) == [MeetingStore.meetingFile, MeetingStore.recordingFile])
        #expect(try await store.recording(for: meeting.id) == Recording(startedAt: startedAt))
    }

    @Test func aRecordedMeetingIsNeverTakenForAnUnfinishedImport() async throws {
        let meeting = try await create(Recording(startedAt: startedAt))

        #expect(try await store.discardIncompleteImports().isEmpty)
        #expect(try await store.meetings().map(\.id) == [meeting.id])
    }

    @Test func theBytesOfTheSegmentsCountOnlyTheirAudioFiles() async throws {
        let meeting = try await create(Recording(startedAt: .now))
        try Data(count: 1_000).write(to: store.url(of: "microphone-1.caf", for: meeting.id))
        try Data(count: 300).write(to: store.url(of: "system-1.caf", for: meeting.id))

        #expect(store.segmentBytes(for: meeting.id) == 1_300)
        #expect(store.segmentBytes(for: UUID()) == 0)
    }

    @Test func aSegmentIsListedBeforeItsFileExists() async throws {
        let meeting = try await create(Recording(startedAt: startedAt))

        let segment = try await store.updateRecording(meeting.id) { try $0.openSegment(.microphone, at: 0.12) }

        let file = store.url(of: segment, for: meeting.id)
        #expect(file == store.folder(for: meeting.id).appending(path: "microphone-1.caf"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try await store.recording(for: meeting.id).segments == [segment])
    }

    @Test func segmentsOpenedAtTheSameTimeAreAllListed() async throws {
        let meeting = try await create(Recording(startedAt: startedAt))

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    try await store.updateRecording(meeting.id) {
                        try $0.openSegment(index.isMultiple(of: 2) ? .microphone : .system, at: Double(index))
                    }
                }
            }
            try await group.waitForAll()
        }

        let files = try await store.recording(for: meeting.id).segments.map(\.file)
        #expect(files.count == 20)
        #expect(Set(files).count == 20)
    }

    @Test func eachChangeReplacesTheFileWholeAndLeavesNothingBehind() async throws {
        let meeting = try await create(Recording(startedAt: startedAt))
        try await store.updateRecording(meeting.id) {
            _ = try $0.openSegment(.system, at: 0.42)
            try $0.openGap(.microphone, .unavailable, at: 3)
        }

        try await store.updateRecording(meeting.id) { _ = try $0.openSegment(.microphone, at: 4) }
        try await store.updateRecording(meeting.id) { $0.stop(.user, at: 30) }

        let recording = try await store.recording(for: meeting.id)
        #expect(recording.segments.map(\.file) == ["system-1.caf", "microphone-1.caf"])
        #expect(recording.gaps.map(\.end) == [4])
        #expect(recording.stopReason == .user)
        #expect(try files(of: meeting.id) == [MeetingStore.meetingFile, MeetingStore.recordingFile])
    }

    @Test func aChangeThatFailsWritesNothing() async throws {
        let meeting = try await create(Recording(startedAt: startedAt))
        try await store.updateRecording(meeting.id) { $0.stop(.user, at: 10) }
        let before = try Data(contentsOf: store.url(of: MeetingStore.recordingFile, for: meeting.id))

        await #expect(throws: RecordingError.stopped) {
            try await store.updateRecording(meeting.id) { try $0.openSegment(.microphone, at: 11) }
        }
        #expect(try Data(contentsOf: store.url(of: MeetingStore.recordingFile, for: meeting.id)) == before)
    }

    @Test(arguments: [
        #"{"formatVersion":2,"startedAt":"2026-12-14T10:42:07Z","tracks":{},"stopReason":"somethingNew"}"#,
        #"{"formatVersion":2,"startedAt":"2026-12-14T10:42:07Z","segments":[],"gaps":[]}"#,
    ])
    func aRecordingFromANewerBilbyIsNeverOverwritten(json: String) async throws {
        let meeting = try await create(Recording(startedAt: startedAt))
        let file = store.url(of: MeetingStore.recordingFile, for: meeting.id)
        try Data(json.utf8).write(to: file)

        await #expect(throws: MeetingStoreError.newerFormat(meeting.id)) {
            try await store.updateRecording(meeting.id) { $0.stop(.interrupted, at: 0) }
        }
        #expect(try Data(contentsOf: file) == Data(json.utf8))
    }

    @Test func aNewerRecordingThatStillDecodesIsReadOnly() async throws {
        let meeting = try await create(Recording(startedAt: startedAt))
        let future = #"{"formatVersion":2,"startedAt":"2026-12-14T10:42:07Z","segments":[],"gaps":[]}"#
        try Data(future.utf8).write(to: store.url(of: MeetingStore.recordingFile, for: meeting.id))

        #expect(try await store.recording(for: meeting.id).isReadOnly)
    }

    @Test func aRecordingNewerThanThisBilbyCanReadIsRefused() async throws {
        let meeting = try await create(Recording(startedAt: startedAt))
        let future = #"{"formatVersion":2,"startedAt":"2026-12-14T10:42:07Z","tracks":{}}"#
        try Data(future.utf8).write(to: store.url(of: MeetingStore.recordingFile, for: meeting.id))

        await #expect(throws: MeetingStoreError.newerFormat(meeting.id)) {
            try await store.recording(for: meeting.id)
        }
    }

    @Test func aMeetingThatIsGoneHasNoRecording() async throws {
        let missing = UUID()

        await #expect(throws: MeetingStoreError.notFound(missing)) {
            try await store.updateRecording(missing) { $0.stop(.user, at: 0) }
        }
        await #expect(throws: MeetingStoreError.notFound(missing)) {
            try await store.recording(for: missing)
        }
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: missing).path))
    }

    @Test func creationNeverReusesAFolderThatIsAlreadyThere() async throws {
        let id = UUID()
        let folder = store.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let voice = folder.appending(path: "microphone-1.caf")
        try Data("someone's voice".utf8).write(to: voice)

        await #expect(throws: CocoaError.self) {
            try await create(Recording(startedAt: startedAt), id: id)
        }
        #expect(try Data(contentsOf: voice) == Data("someone's voice".utf8))
        #expect(try files(of: id) == ["microphone-1.caf"])
    }
}
