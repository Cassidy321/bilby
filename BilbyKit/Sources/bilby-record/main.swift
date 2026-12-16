import BilbyAudio
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let assembly = Assembly(arguments: arguments)
let watch = CallWatch(arguments: arguments)
let asks = Array(arguments) == ["--ask"]
let recording = assembly == nil && watch == nil && !asks ? CallRecording(arguments: arguments) : nil
guard assembly != nil || watch != nil || asks || recording != nil else {
    Console.error(CallRecording.usage)
    exit(EX_USAGE)
}
if recording != nil || asks { Responsibility.takeIt() }
do {
    try await assembly?.run()
    await watch?.run()
    if asks { await CallAudioAccess.ask() }
    try await recording?.run()
} catch {
    Console.error("bilby-record: \(error)")
    exit(EXIT_FAILURE)
}
