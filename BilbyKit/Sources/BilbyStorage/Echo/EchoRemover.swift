enum EchoError: Error {
    case incompleteBlock
    case noFourierTransform
}

struct EchoLevels: Equatable {
    let before: [Float]
    let after: [Float]
}

enum EchoRemover {
    static let sampleRate = 16_000
    static let sliceLength = 30 * sampleRate
    static let blockSize = 10 * sampleRate
    static let fadeLength = sampleRate / 50

    fileprivate static func copy(_ microphone: SampleWindow, to write: ([Float]) throws -> Void) throws -> EchoLevels {
        var microphone = microphone
        var meter = PowerMeter()
        for start in stride(from: 0, to: microphone.count, by: sliceLength) {
            let samples = try microphone.samples(in: start..<min(start + sliceLength, microphone.count))
            meter.add(samples)
            try write(samples)
        }
        return EchoLevels(before: meter.levels(), after: meter.levels())
    }

    fileprivate static func clean(
        _ microphone: SampleWindow, _ slices: [EchoSlice], reference: EchoReference, to write: ([Float]) throws -> Void
    ) throws -> EchoLevels {
        var microphone = microphone
        var reference = reference
        let canceller = EchoCanceller()
        let suppressor = try EchoSuppressor()
        let delay = EchoSuppressor.hop
        var before = PowerMeter()
        var after = PowerMeter()
        var wasCleaned: Bool?
        for slice in slices {
            let delayed = try microphone.samples(in: slice.range.lowerBound - delay..<slice.range.upperBound)
            let original = Array(delayed.dropFirst(delay))
            let played = try reference.samples(for: slice.range)

            if slice.warmsUp { _ = canceller.cancel(microphone: original, reference: played) }
            let cancelled =
                slice.isCleaned
                ? canceller.cancel(microphone: original, reference: played)
                : (residual: original, echo: [Float](repeating: 0, count: original.count))
            let suppressed = suppressor.suppress(
                residual: cancelled.residual, echo: cancelled.echo, isLast: slice.range.upperBound == microphone.count)

            let mixed = crossfade(
                Array(delayed.prefix(suppressed.count)), suppressed, from: wasCleaned ?? slice.isCleaned,
                to: slice.isCleaned, at: delay)
            let output = Array(mixed.dropFirst(slice.range.lowerBound == 0 ? delay : 0))
            before.add(original)
            after.add(output)
            try write(output)
            wasCleaned = slice.isCleaned
        }
        return EchoLevels(before: before.levels(), after: after.levels())
    }

    static func crossfade(
        _ original: [Float], _ cleaned: [Float], from wasCleaned: Bool, to isCleaned: Bool, at start: Int
    ) -> [Float] {
        var result = isCleaned ? cleaned : original
        guard wasCleaned != isCleaned else { return result }
        let leaving = wasCleaned ? cleaned : original
        for index in 0..<min(start + fadeLength, result.count) {
            let share = Float(max(0, index - start + 1)) / Float(fadeLength)
            result[index] = share * result[index] + (1 - share) * leaving[index]
        }
        return result
    }
}

extension AudioWork {
    func removeEcho(
        count: Int, blockSize: Int = EchoRemover.blockSize, microphone: @escaping SampleWindow.Read,
        call: @escaping SampleWindow.Read, write: ([Float]) throws -> Void
    ) throws -> EchoLevels {
        let microphone = SampleWindow(count: count, blockSize: blockSize, read: microphone)
        let call = SampleWindow(count: count, blockSize: blockSize, read: call)
        let windows = try EchoAligner().windows(microphone: microphone, call: call)
        let alignment = EchoAlignment(windows)
        let slices = alignment?.slices(of: count) ?? []
        guard let alignment, slices.contains(where: \.isCleaned) else {
            return try EchoRemover.copy(microphone, to: write)
        }
        return try EchoRemover.clean(
            microphone, slices, reference: EchoReference(call: call, alignment: alignment), to: write)
    }
}
