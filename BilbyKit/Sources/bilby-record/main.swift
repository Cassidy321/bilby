import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.first == "--system", let recording = SystemRecording(arguments: arguments.dropFirst()) else {
    Console.error(SystemRecording.usage)
    exit(EX_USAGE)
}
Responsibility.takeIt()
do {
    try await recording.run()
} catch {
    Console.error("bilby-record: \(error)")
    exit(EXIT_FAILURE)
}
