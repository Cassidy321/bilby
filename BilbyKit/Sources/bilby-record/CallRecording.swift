import AVFoundation
import BilbyAudio
import BilbyCore
import BilbyStorage
import Foundation

struct CallRecording {
    static let usage = """
        usage: bilby-record <folder> <seconds> [--play <audio file>]
               bilby-record --assemble <folder>
        """

    let folder: URL
    let duration: Duration
    let sound: URL?

    init?(arguments: ArraySlice<String>) {
        let arguments = Array(arguments)
        guard arguments.count == 2 || (arguments.count == 4 && arguments[2] == "--play"),
            let seconds = Double(arguments[1]), seconds.isFinite, seconds > 0
        else { return nil }
        folder = URL(filePath: arguments[0], directoryHint: .isDirectory)
        duration = .seconds(seconds)
        sound = arguments.count == 4 ? URL(filePath: arguments[3]) : nil
    }

    func run() async throws {
        let store = MeetingStore(root: folder)
        let recorder = CallRecorder(store: store)
        let watching = Task { await StatusLog(recorder.statuses) }
        let starting = ContinuousClock.now
        let id = try await recorder.start(title: "bilby-record")
        Console.line("meeting: \(store.folder(for: id).path), started in \(starting.duration(to: .now))")
        let player = try sound.map { try AVAudioPlayer(contentsOf: $0) }
        player?.play()
        await Interruption.wait(for: duration)
        player?.stop()

        var failure: (any Error)?
        let stopping = ContinuousClock.now
        do {
            try await recorder.stop()
        } catch {
            failure = error
        }
        Console.line("stopped in \(stopping.duration(to: .now))")
        let log = await watching.value
        let written = try await store.recording(for: id)

        Console.line("statuses: \(log.count), at most \(log.busiestSecond) in one second")
        Console.line("alerts seen: \(log.alerts.map { "\($0)" }.sorted().joined(separator: "; "))")
        for segment in written.segments {
            let file = try AVAudioFile(forReading: store.url(of: segment, for: id))
            let seconds = Double(file.length) / file.fileFormat.sampleRate
            Console.line(
                String(
                    format: "segment %@ at %.3f s, %.3f s at %.0f Hz", segment.file, segment.start, seconds,
                    file.fileFormat.sampleRate))
        }
        for gap in written.gaps {
            Console.line(
                String(
                    format: "gap %@ %@ from %.3f to %@", gap.track.rawValue, gap.reason.rawValue, gap.start,
                    gap.end.map { String(format: "%.3f", $0) } ?? "open"))
        }
        Console.line("stop reason: \(written.stopReason?.rawValue ?? "none")")
        if let failure { throw failure }
        try await Assembly.assemble(id, in: store)
    }
}

private struct StatusLog {
    var count = 0
    var busiestSecond = 0
    var alerts: Set<String> = []

    init(_ stream: AsyncStream<CallStatus>) async {
        var times: [ContinuousClock.Instant] = []
        var lastLine: ContinuousClock.Instant?
        for await status in stream {
            let now = ContinuousClock.now
            times.append(now)
            for alert in status.alerts { alerts.insert(Self.name(alert)) }
            if lastLine.map({ $0.duration(to: now) >= .seconds(1) }) ?? true {
                lastLine = now
                Console.line(Self.line(status))
            }
        }
        count = times.count
        busiestSecond =
            times.indices.map { first in
                times[first...].prefix { times[first].duration(to: $0) < .seconds(1) }.count
            }.max() ?? 0
    }

    private static func line(_ status: CallStatus) -> String {
        let megabytes = Double(status.bytesWritten) / 1_000_000
        let free = status.availableCapacity.map { String(format: "%.1f GB free", Double($0) / 1_000_000_000) } ?? "?"
        let alerts = status.alerts.map(name).joined(separator: ", ")
        return String(format: "%7.2f s %@ ", status.duration, "\(status.phase)")
            + "mic \(status.microphone) \(Console.decibels(status.microphoneLevel)), "
            + "call \(Console.decibels(status.callLevel)), "
            + String(format: "%.2f MB written, ", megabytes) + free + (alerts.isEmpty ? "" : ", alerts: \(alerts)")
    }

    private static func name(_ alert: CallAlert) -> String {
        switch alert {
        case .heardNothingFromTheCall: "heard nothing from the call"
        case .microphoneChanged(let at, let interruption):
            String(format: "microphone changed at %.2f after %.2f s", at, interruption)
        case .microphoneLost(let since): String(format: "microphone lost since %.2f", since)
        case .builtInSpeakers: "built-in speakers"
        case .lowDisk(let available, let left):
            String(format: "low disk: %.0f MB, %.0f min left", Double(available) / 1_000_000, left / 60)
        }
    }
}

private enum Interruption {
    static func wait(for duration: Duration) async {
        let signals = AsyncStream<Void> { continuation in
            let sources = [SIGINT, SIGTERM].map { number in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number)
                source.setEventHandler { continuation.yield() }
                source.resume()
                return source
            }
            continuation.onTermination = { _ in
                for source in sources { source.cancel() }
            }
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: duration) }
            group.addTask {
                for await _ in signals { return }
            }
            await group.next()
            group.cancelAll()
        }
    }
}
