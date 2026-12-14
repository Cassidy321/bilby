public struct SystemAudioFormat: Hashable, Sendable {
    public var sampleRate: Double
    public var channels: Int
    public var firstTapBuffer: Int

    public init(sampleRate: Double, channels: Int = 2, firstTapBuffer: Int = 0) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.firstTapBuffer = firstTapBuffer
    }
}

public protocol SystemAudioSource: AnyObject {
    func open() throws -> SystemAudioFormat
    func format() throws -> SystemAudioFormat
    func start(filling ring: AudioRing) throws
    func stop()
}
