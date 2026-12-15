import Foundation

let arguments = CommandLine.arguments.dropFirst()
let assembly = Assembly(arguments: arguments)
let recording = assembly == nil ? CallRecording(arguments: arguments) : nil
guard assembly != nil || recording != nil else {
    Console.error(CallRecording.usage)
    exit(EX_USAGE)
}
if recording != nil { Responsibility.takeIt() }
do {
    try await assembly?.run()
    try await recording?.run()
} catch {
    Console.error("bilby-record: \(error)")
    exit(EXIT_FAILURE)
}
