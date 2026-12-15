import AVFoundation
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyAudio

@Suite(.serialized, .timeLimit(.minutes(1)), .scratch)
struct SegmentWriterTests {
    private let segment = Scratch.folder.appending(path: "microphone-1.caf")

    private func append(_ samples: [Float], channels: Int = 1, to writer: SegmentWriter) throws {
        try samples.withUnsafeBufferPointer { try writer.append($0, channels: channels) }
    }

    @Test func writesSixteenBitMonoThatAVAudioFileReads() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 48_000)
        try append([0, 0.5, -0.5, 1, -1], to: writer)
        try writer.close()

        let file = try AVAudioFile(forReading: segment)
        let format = file.fileFormat.streamDescription.pointee
        #expect(format.mFormatID == kAudioFormatLinearPCM)
        #expect(format.mBitsPerChannel == 16)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.sampleRate == 48_000)
        #expect(try SegmentFile.samples(of: segment) == [0, 16_384, -16_384, 32_767, -32_767])
    }

    @Test func keepsTheRateOfItsSource() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 44_100)
        try append([0.25], to: writer)
        try writer.close()

        #expect(try AVAudioFile(forReading: segment).fileFormat.sampleRate == 44_100)
    }

    @Test func mixesTheTapsTwoChannelsIntoOne() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 48_000)
        try append([0.5, -0.5, 0.5, 0.5, 1, 0], channels: 2, to: writer)
        try writer.close()

        #expect(try SegmentFile.samples(of: segment) == [0, 16_384, 16_384])
    }

    @Test func clipsWhatIsTooLoudAndSilencesWhatIsNotANumber() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 48_000)
        try append([1.5, -2, .nan, .infinity, -.infinity, .signalingNaN], to: writer)
        try writer.close()

        #expect(try SegmentFile.samples(of: segment) == [32_767, -32_767, 0, 32_767, -32_767, 0])
    }

    @Test func eachAppendIsInTheFileBeforeItReturns() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 48_000)

        for block in 1...3 {
            try append([Float](repeating: 0.5, count: 4_800), to: writer)
            #expect(try SegmentFile.samples(of: segment).count == block * 4_800)
        }
        #expect(try SegmentFile.dataSize(of: segment) == -1)
        #expect(writer.frames == 14_400)
    }

    @Test func reachesTheDriveEveryTenSecondsOfAudio() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 1_000)
        var onDrive: [Int64] = []

        for _ in 1...25 {
            try append([Float](repeating: 0.1, count: 1_000), to: writer)
            onDrive.append(writer.framesOnDrive)
        }
        try writer.close()

        #expect(onDrive.filter { $0 > 0 }.count == 16)
        #expect(Set(onDrive) == [0, 10_000, 20_000])
        #expect(writer.framesOnDrive == 25_000)
    }

    @Test func truncatingKeepsTheBeginningAndLeavesAFileThatCanGrowAgain() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 48_000)
        try append([0.5, 0.5, 0, 0], to: writer)

        try writer.truncate(to: 9)
        #expect(writer.frames == 4)
        try writer.truncate(to: 2)
        try append([-0.5], to: writer)
        try writer.close()

        #expect(try SegmentFile.samples(of: segment) == [16_384, 16_384, -16_384])
        #expect(try SegmentFile.dataSize(of: segment) == 4 + 6)
        #expect(throws: SegmentWriterError.closed) { try writer.truncate(to: 0) }
    }

    @Test func closingWritesTheSizeOfTheAudio() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 48_000)
        try append([Float](repeating: 0.5, count: 1_000), to: writer)

        try writer.close()

        #expect(try SegmentFile.dataSize(of: segment) == 4 + 2_000)
        #expect(try SegmentFile.samples(of: segment).count == 1_000)
        #expect(throws: SegmentWriterError.closed) { try append([0.5], to: writer) }
        try writer.close()
    }

    @Test func anEmptySegmentIsStillAFile() throws {
        let writer = try SegmentWriter(creating: segment, sampleRate: 48_000)
        try writer.close()

        #expect(try AVAudioFile(forReading: segment).length == 0)
    }

    @Test func neverOverwritesAFileThatIsAlreadyThere() throws {
        try Data("someone's voice".utf8).write(to: segment)

        #expect {
            try SegmentWriter(creating: segment, sampleRate: 48_000)
        } throws: { error in
            (error as? CocoaError)?.code == .fileWriteFileExists
        }
        #expect(try Data(contentsOf: segment) == Data("someone's voice".utf8))
    }

    @Test func refusesARateThatIsNotOne() {
        for rate in [0, -48_000, .nan, .infinity] {
            #expect(throws: SegmentWriterError.invalidSampleRate) {
                try SegmentWriter(creating: segment, sampleRate: rate)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: segment.path))
    }

    @Test func writesWhatTheRingHolds() throws {
        let ring = try AudioRing(seconds: 1, sampleRate: 48_000, channels: 2)
        let writer = try SegmentWriter(creating: segment, sampleRate: 48_000)
        TestInput(planar: [[0.5, 0.25], [0.5, -0.25]]).deliver(to: ring, hostTime: 1)
        TestInput(interleaved: [1, 0, -1, 0], channels: 2).deliver(to: ring, hostTime: 2)

        try ring.drain { packet in try writer.append(packet.samples, channels: packet.channels) }
        try writer.close()

        #expect(try SegmentFile.samples(of: segment) == [16_384, 0, 16_384, -16_384])
    }
}
