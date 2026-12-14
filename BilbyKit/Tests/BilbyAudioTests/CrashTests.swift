import BilbyTestSupport
import Foundation
import Testing

@Suite(.serialized, .timeLimit(.minutes(1)), .scratch)
struct CrashTests {
    private final class BundleMarker {}

    private var crashWriter: URL {
        get throws {
            let products = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
            let tool = products.appending(path: "CrashWriter")
            try #require(FileManager.default.isExecutableFile(atPath: tool.path), "No CrashWriter in \(products.path)")
            return tool
        }
    }

    @Test func aSegmentKilledWhileWritingReadsBackToItsLastBlock() async throws {
        let segment = Scratch.folder.appending(path: "system-1.caf")
        let output = Pipe()
        let child = Process()
        child.executableURL = try crashWriter
        child.arguments = [segment.path]
        child.standardOutput = output
        try child.run()

        var lastBlock = 0
        for try await line in output.fileHandleForReading.bytes.lines {
            lastBlock = try #require(Int(line))
            if lastBlock >= 240_000 { break }
        }
        kill(child.processIdentifier, SIGKILL)
        child.waitUntilExit()

        #expect(child.terminationReason == .uncaughtSignal)
        #expect(child.terminationStatus == SIGKILL)
        let samples = try SegmentFile.samples(of: segment)
        #expect(samples.count >= lastBlock)
        #expect(try SegmentFile.dataSize(of: segment) == -1)
        let mismatch = samples.indices.first { samples[$0] != Int16($0 % 16_384 - 8_192) }
        #expect(mismatch == nil)
    }
}
