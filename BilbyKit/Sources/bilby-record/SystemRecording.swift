import AVFoundation
import BilbyAudio
import BilbyCore
import BilbyStorage
import Foundation

struct SystemRecording {
    static let usage = "usage: bilby-record --system <folder> <seconds> [--play <audio file>]"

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
        let clock = RecordingClock(clickedAt: Date(), reading: .now())
        let recording = Recording(startedAt: clock.startedAt)
        let meeting = Meeting.recorded(recording, title: "bilby-record")
        try await store.create(meeting, recording: recording)
        Console.line("meeting: \(store.folder(for: meeting.id).path)")
        Console.line("default output is the built-in speakers: \(try DefaultOutput.isBuiltInSpeakers())")

        let capture = SystemAudioCapture(store: store, meeting: meeting.id, clock: clock)
        let watching = Task { await ReportLog(capture.reports) }
        let starting = ContinuousClock.now
        try await capture.start()
        let format = await capture.format
        Console.line(
            "started in \(starting.duration(to: .now)) at \(format?.sampleRate ?? 0) Hz, "
                + "\(format?.channels ?? 0) channels from input buffer \(format?.firstTapBuffer ?? 0)")
        let player = try sound.map { try AVAudioPlayer(contentsOf: $0) }
        player?.play()
        try await Task.sleep(for: duration)
        player?.stop()

        var failure: (any Error)?
        do {
            try await capture.stop()
        } catch {
            failure = error
        }
        let end = HostTimeReading.now()
        try await store.updateRecording(meeting.id) {
            $0.stop(.user, at: clock.seconds(atHostTime: end.absolute, readAt: end))
        }
        let log = await watching.value
        let counters = await capture.counters
        let written = try await store.recording(for: meeting.id)

        Console.line("reports: \(log.reports), at most \(log.busiestSecond) in one second")
        Console.line("hearing: \(log.hearing), heard nothing from the call: \(log.heardNothing)")
        Console.line("first sound after: \(log.firstSound.map { "\($0)" } ?? "never")")
        Console.line("loudest 50 ms window: \(Console.decibels(log.loudest))")
        Console.line(
            "buffers: \(counters.buffers), silent: \(counters.silentBuffers), frames: \(counters.framesWritten), "
                + "dropped frames: \(counters.droppedFrames)")
        for segment in written.segments {
            Console.line("segment \(segment.file) at \(segment.start) s")
        }
        Console.line("stop reason: \(written.stopReason?.rawValue ?? "none"), gaps: \(written.gaps.count)")
        if let failure { throw failure }
    }
}

private struct ReportLog {
    var reports = 0
    var busiestSecond = 0
    var loudest: Float?
    var hearing = SystemAudioCapture.Hearing.noBuffer
    var heardNothing = false
    var firstSound: Duration?

    init(_ stream: AsyncStream<SystemAudioCapture.Report>) async {
        let start = ContinuousClock.now
        var times: [ContinuousClock.Instant] = []
        var lastLine = start
        for await report in stream {
            let now = ContinuousClock.now
            times.append(now)
            if report.hearing == .sound, firstSound == nil { firstSound = start.duration(to: now) }
            if let level = report.level { loudest = max(loudest ?? 0, level) }
            hearing = report.hearing
            heardNothing = heardNothing || report.heardNothingFromTheCall
            if lastLine.duration(to: now) >= .seconds(1) {
                lastLine = now
                Console.line(
                    "\(start.duration(to: now)): \(report.hearing), \(Console.decibels(report.level))"
                        + (report.heardNothingFromTheCall ? ", heard nothing from the call" : ""))
            }
        }
        reports = times.count
        busiestSecond =
            times.indices.map { first in
                times[first...].prefix { times[first].duration(to: $0) < .seconds(1) }.count
            }.max() ?? 0
    }
}
