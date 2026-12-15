import AVFoundation
import BilbyCore
import BilbyStorage
import Foundation

struct Assembly {
    let folder: URL

    init?(arguments: ArraySlice<String>) {
        let arguments = Array(arguments)
        guard arguments.count == 2, arguments[0] == "--assemble" else { return nil }
        folder = URL(filePath: arguments[1], directoryHint: .isDirectory)
    }

    func run() async throws {
        let store = MeetingStore(root: folder)
        for meeting in try await store.meetings() where meeting.origin.kind == .recorded {
            try await Self.assemble(meeting.id, in: store)
        }
    }

    static func assemble(_ id: UUID, in store: MeetingStore) async throws {
        let starting = ContinuousClock.now
        let meeting = try await RecordingAssembler(store: store).assemble(id)
        let elapsed = starting.duration(to: .now) / .seconds(1)
        Console.line(
            String(
                format: "assembled %.3f s of call in %.2f s, from %.1f MB", meeting.duration, elapsed,
                Double(meeting.origin.fileSize ?? 0) / 1_000_000))
        for url in Recording.Track.allCases.map({ store.url(of: $0, for: id) }) + [store.audioURL(for: id)]
        where FileManager.default.fileExists(atPath: url.path) {
            let file = try AVAudioFile(forReading: url)
            let speech = try await AudioAnalysis.speechLevel(of: url)
            Console.line(
                String(
                    format: "%@: %.3f s, speech at %@", url.lastPathComponent,
                    Double(file.length) / file.fileFormat.sampleRate,
                    speech.map { String(format: "%.1f dBFS", $0) } ?? "none"))
        }
    }
}
