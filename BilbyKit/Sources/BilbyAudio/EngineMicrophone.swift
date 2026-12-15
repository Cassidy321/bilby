import AVFoundation
import BilbyCore

enum MicrophoneError: Error {
    case noInput
}

actor EngineMicrophone: MicrophoneSource {
    private static let tapSeconds = 0.1

    private let queue = DispatchSerialQueue(label: "io.github.cassidy321.bilby.microphone")
    private var engine: AVAudioEngine?
    private var observer: (any NSObjectProtocol)?

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start(delivering deliver: @escaping @Sendable (MicrophoneEvent) -> Void) throws {
        shutDown()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicrophoneError.noInput }
        self.engine = engine
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { @Sendable _ in deliver(.configurationChanged) }
        input.installTap(
            onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * Self.tapSeconds), format: nil,
            block: Self.tap(delivering: deliver))
        deliver(.opened(microphone: InputDevice.defaultName()))
        do {
            engine.prepare()
            try engine.start()
        } catch {
            shutDown()
            throw error
        }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
    }

    func shutDown() {
        stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine = nil
    }

    private nonisolated static func tap(
        delivering deliver: @escaping @Sendable (MicrophoneEvent) -> Void
    ) -> AVAudioNodeTapBlock {
        { @Sendable buffer, time in
            if let buffer = MicrophoneBuffer(buffer, at: time, readAt: .now()) { deliver(.buffer(buffer)) }
        }
    }
}

extension MicrophoneBuffer {
    init?(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime, readAt reading: HostTimeReading) {
        let channels = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        guard channels > 0, frames > 0, let data = buffer.floatChannelData else { return nil }
        let isInterleaved = buffer.format.isInterleaved
        let samples = (0..<frames).map { frame in
            var sum: Float = 0
            for channel in 0..<channels {
                sum += isInterleaved ? data[0][frame * channels + channel] : data[channel][frame]
            }
            return sum / Float(channels)
        }
        let length = AVAudioTime.hostTime(forSeconds: Double(frames) / buffer.format.sampleRate)
        let capturedFrom = reading.absolute > length ? reading.absolute - length : 0
        self.init(
            hostTime: time.isHostTimeValid ? time.hostTime : capturedFrom, capturedAt: reading,
            sampleRate: buffer.format.sampleRate, samples: samples)
    }
}
