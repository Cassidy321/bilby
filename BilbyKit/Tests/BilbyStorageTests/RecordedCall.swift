import AVFoundation
import Accelerate
import BilbyAudio
import BilbyCore
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyStorage

struct RecordedCall {
    let store: MeetingStore
    let id: UUID

    var folder: URL { store.folder(for: id) }

    static func start(in root: URL = Scratch.folder.appending(path: "Meetings")) async throws -> RecordedCall {
        let store = MeetingStore(root: root)
        let recording = Recording(startedAt: Date(timeIntervalSince1970: 1_797_244_927))
        let meeting = Meeting.recorded(recording, title: "Appel")
        try await store.create(meeting, recording: recording)
        return RecordedCall(store: store, id: meeting.id)
    }

    @discardableResult
    func record(
        _ track: Recording.Track, at start: TimeInterval, _ samples: [Float], rate: Int = 48_000, closing: Bool = true
    ) async throws -> URL {
        let segment = try await store.updateRecording(id) { try $0.openSegment(track, at: start) }
        let file = store.url(of: segment, for: id)
        let writer = try SegmentWriter(creating: file, sampleRate: Double(rate))
        try samples.withUnsafeBufferPointer { try writer.append($0, channels: 1) }
        if closing { try writer.close() }
        return file
    }

    func stop(at end: TimeInterval) async throws {
        try await store.updateRecording(id) { $0.stop(.user, at: end) }
    }

    func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func segments() throws -> [String: Data] {
        try files().filter { $0.hasSuffix(".caf") }.reduce(into: [:]) { segments, name in
            segments[name] = try Data(contentsOf: folder.appending(path: name))
        }
    }

    func copy(to root: URL) throws -> RecordedCall {
        let store = MeetingStore(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder, to: store.folder(for: id))
        return RecordedCall(store: store, id: id)
    }

    func audio(_ name: String) throws -> Playback {
        try Playback(folder.appending(path: name))
    }
}

struct Playback {
    static let rate = 44_100
    let samples: [Float]

    init(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.sampleRate == Double(Self.rate))
        #expect(file.fileFormat.channelCount == 1)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    subscript(seconds: Range<Double>) -> [Float] {
        let start = min(Int(seconds.lowerBound * Double(Self.rate)), samples.count)
        return Array(samples[start..<min(Int(seconds.upperBound * Double(Self.rate)), samples.count)])
    }

    func level(_ seconds: Range<Double>) -> Float {
        10 * log10f(max(vDSP.meanSquare(self[seconds]), 1e-16))
    }

    func hasClick(at time: Double, within tolerance: Double = 0.001) -> Bool {
        let heard = self[max(0, time - 0.1)..<time + 0.1]
        let before = min(time, 0.1)
        guard let peak = heard.map(abs).max(), peak > 0.1, let first = heard.firstIndex(where: { abs($0) > peak / 2 })
        else { return false }
        return abs(Double(first) / Double(Self.rate) - before) < tolerance
    }
}

extension Playback: CustomTestStringConvertible {
    var testDescription: String { "\(Double(samples.count) / Double(Self.rate)) s" }
}

extension Sound {
    static func silence(_ seconds: Double, rate: Int = 48_000) -> [Float] {
        [Float](repeating: 0, count: Int((seconds * Double(rate)).rounded()))
    }

    static func clicks(_ seconds: Double, at times: [Double], rate: Int = 48_000) -> [Float] {
        var samples = silence(seconds, rate: rate)
        for time in times {
            let start = Int((time * Double(rate)).rounded())
            for index in 0..<rate / 1_000 {
                samples[start + index] = 0.8 * cosf(2 * .pi * 2_000 * Float(index) / Float(rate))
            }
        }
        return samples
    }

    static func tone(_ seconds: Double, at decibels: Float = -20, hertz: Float = 440, rate: Int = 48_000) -> [Float] {
        let peak = powf(10, decibels / 20) * sqrtf(2)
        return (0..<Int((seconds * Double(rate)).rounded())).map {
            peak * sinf(2 * .pi * hertz * Float($0 % (rate * 10)) / Float(rate))
        }
    }
}
