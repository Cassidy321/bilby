import BilbyAudio
import Foundation

guard CommandLine.arguments.count == 2 else { exit(EX_USAGE) }
let writer = try SegmentWriter(creating: URL(filePath: CommandLine.arguments[1]), sampleRate: 48_000)
let frames = 4_800
var block = [Float](repeating: 0, count: frames * 2)
var written = 0
while true {
    for frame in 0..<frames {
        let value = Float((written + frame) % 16_384 - 8_192) / Float(Int16.max)
        block[frame * 2] = value + 0.5
        block[frame * 2 + 1] = value - 0.5
    }
    try block.withUnsafeBufferPointer { try writer.append($0, channels: 2) }
    written += frames
    FileHandle.standardOutput.write(Data("\(written)\n".utf8))
}
