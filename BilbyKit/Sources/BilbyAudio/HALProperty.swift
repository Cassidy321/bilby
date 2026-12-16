import CoreAudio

public struct HALError: Error, Hashable {
    public let call: String
    public let status: OSStatus

    static func check(_ status: OSStatus, _ call: @autoclosure () -> String) throws {
        guard status == kAudioHardwareNoError else { throw HALError(call: call(), status: status) }
    }
}

enum HALProperty {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func read<Value>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        qualifier: UnsafeRawBufferPointer? = nil, initial: Value
    ) throws -> Value {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        let status = withUnsafeMutablePointer(to: &value) { value in
            AudioObjectGetPropertyData(
                object, &address, UInt32(qualifier?.count ?? 0), qualifier?.baseAddress, &size, value)
        }
        try HALError.check(status, "AudioObjectGetPropertyData \(code(selector))")
        return value
    }

    static func string(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) throws -> String {
        let value: Unmanaged<CFString>? = try read(selector, of: object, initial: nil)
        guard let value else { throw HALError(call: "AudioObjectGetPropertyData \(code(selector))", status: 0) }
        return value.takeRetainedValue() as String
    }

    static func objects(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID
    ) throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        try HALError.check(
            AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size),
            "AudioObjectGetPropertyDataSize \(code(selector))")
        var objects = [AudioObjectID](
            repeating: AudioObjectID(kAudioObjectUnknown), count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        try HALError.check(
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, &objects),
            "AudioObjectGetPropertyData \(code(selector))")
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    static func bufferCount(of device: AudioObjectID, scope: AudioObjectPropertyScope) throws -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        try HALError.check(
            AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size), "AudioObjectGetPropertyDataSize")
        let list = UnsafeMutableRawPointer.allocate(
            byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size),
            alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { list.deallocate() }
        try HALError.check(
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, list), "AudioObjectGetPropertyData")
        return Int(list.assumingMemoryBound(to: AudioBufferList.self).pointee.mNumberBuffers)
    }

    static func defaultOutputDevice() throws -> AudioObjectID {
        try read(kAudioHardwarePropertyDefaultOutputDevice, of: system, initial: AudioObjectID(kAudioObjectUnknown))
    }

    static func code(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        guard bytes.allSatisfy({ (0x20..<0x7F).contains($0) }) else { return String(value) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
