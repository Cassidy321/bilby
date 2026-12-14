import Foundation

guard let recording = CallRecording(arguments: CommandLine.arguments.dropFirst()) else {
    Console.error(CallRecording.usage)
    exit(EX_USAGE)
}
Responsibility.takeIt()
do {
    try await recording.run()
} catch {
    Console.error("bilby-record: \(error)")
    exit(EXIT_FAILURE)
}
