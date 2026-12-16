import BilbyAudio
import Foundation

struct CallWatch {
    let duration: Duration

    init?(arguments: ArraySlice<String>) {
        let arguments = Array(arguments)
        guard arguments.count == 2, arguments[0] == "--watch", let seconds = Double(arguments[1]),
            seconds.isFinite, seconds > 0
        else { return nil }
        duration = .seconds(seconds)
    }

    func run() async {
        let watching = Task {
            var shown: String?
            while !Task.isCancelled {
                let description = await Self.describe()
                if description != shown { Console.line("\(Date.now.formatted(.iso8601)) \(description)") }
                shown = description
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        await Interruption.wait(for: duration)
        watching.cancel()
        await watching.value
    }

    private static func describe() async -> String {
        let ongoing = await AudioProcesses.ongoingCall()
        let name = ongoing?.app.map { "call in \($0.name) (\($0.bundleIdentifier ?? "no identifier"))" }
        let call = name ?? (ongoing == nil ? "no call" : "call without a name")
        let processes = (try? AudioProcesses.active()) ?? []
        let lines = processes.filter(\.usesMicrophone).map { process in
            "\n  \(process.bundleIdentifier) \(process.path ?? "no path")\(process.playsSound ? ", plays sound" : "")"
        }
        return call + lines.sorted().joined()
    }
}
