import CoreAudio
import Foundation
import os

public final class ProcessTap: SystemAudioSource {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Bilby", category: "system-audio")
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var running = false
    private var ring: AudioRing?

    public init() {}

    deinit {
        stop()
    }

    public func open() throws -> SystemAudioFormat {
        stop()
        do {
            let ownProcess = try Self.ownProcess()
            if ownProcess == kAudioObjectUnknown {
                logger.error("No process object for Bilby: the tap excludes nothing")
            }
            let description = CATapDescription(
                stereoGlobalTapButExcludeProcesses: ownProcess == kAudioObjectUnknown ? [] : [ownProcess])
            description.uuid = UUID()
            description.name = "Bilby"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try HALError.check(AudioHardwareCreateProcessTap(description, &tap), "AudioHardwareCreateProcessTap")
            let output = try HALProperty.string(kAudioDevicePropertyDeviceUID, of: HALProperty.defaultOutputDevice())
            let settings: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Bilby",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: output,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]
                ],
            ]
            try HALError.check(
                AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate),
                "AudioHardwareCreateAggregateDevice")
            return try format()
        } catch {
            stop()
            throw error
        }
    }

    public func format() throws -> SystemAudioFormat {
        let tapFormat = try HALProperty.read(kAudioTapPropertyFormat, of: tap, initial: AudioStreamBasicDescription())
        return SystemAudioFormat(
            sampleRate: try HALProperty.read(kAudioDevicePropertyNominalSampleRate, of: aggregate, initial: 0),
            channels: Int(tapFormat.mChannelsPerFrame),
            firstTapBuffer: Self.firstTapBuffer(
                inputBuffers: try HALProperty.bufferCount(of: aggregate, scope: kAudioObjectPropertyScopeInput),
                tap: tapFormat))
    }

    public func start(filling ring: AudioRing) throws {
        guard ioProc == nil else {
            throw HALError(call: "AudioDeviceCreateIOProcID", status: kAudioHardwareIllegalOperationError)
        }
        do {
            self.ring = ring
            try HALError.check(
                AudioDeviceCreateIOProcID(aggregate, AudioRing.inputProc, ring.context, &ioProc),
                "AudioDeviceCreateIOProcID")
            try HALError.check(AudioDeviceStart(aggregate, ioProc), "AudioDeviceStart")
            running = true
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        var ringIsFree = true
        if let ioProc {
            if running { report(AudioDeviceStop(aggregate, ioProc), "AudioDeviceStop") }
            ringIsFree = report(AudioDeviceDestroyIOProcID(aggregate, ioProc), "AudioDeviceDestroyIOProcID")
        }
        ioProc = nil
        running = false
        if aggregate != kAudioObjectUnknown {
            let destroyed = report(
                AudioHardwareDestroyAggregateDevice(aggregate), "AudioHardwareDestroyAggregateDevice")
            ringIsFree = ringIsFree || destroyed
            aggregate = AudioObjectID(kAudioObjectUnknown)
        }
        if !ringIsFree, let ring { Self.keepForever(ring) }
        ring = nil
        if tap != kAudioObjectUnknown {
            report(AudioHardwareDestroyProcessTap(tap), "AudioHardwareDestroyProcessTap")
            tap = AudioObjectID(kAudioObjectUnknown)
        }
    }

    @discardableResult
    private func report(_ status: OSStatus, _ call: String) -> Bool {
        guard status != kAudioHardwareNoError else { return true }
        logger.error("\(call, privacy: .public) failed: \(status, privacy: .public)")
        return false
    }

    static func firstTapBuffer(inputBuffers: Int, tap: AudioStreamBasicDescription) -> Int {
        let planar = tap.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        return max(0, inputBuffers - (planar ? Int(tap.mChannelsPerFrame) : 1))
    }

    private static func keepForever(_ ring: AudioRing) {
        _ = Unmanaged.passRetained(ring)
    }

    private static func ownProcess() throws -> AudioObjectID {
        try withUnsafeBytes(of: getpid()) { pid in
            try HALProperty.read(
                kAudioHardwarePropertyTranslatePIDToProcessObject, of: HALProperty.system, qualifier: pid,
                initial: AudioObjectID(kAudioObjectUnknown))
        }
    }
}
