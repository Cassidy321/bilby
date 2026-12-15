import Accelerate

struct EchoWindow: Equatable {
    let center: Double
    let lag: Double
    let isSharp: Bool
}

struct EchoSlice: Equatable {
    let range: Range<Int>
    let isCleaned: Bool
    let warmsUp: Bool
}

struct EchoAlignment {
    private static let tolerance = 0.02 * Double(EchoRemover.sampleRate)
    private static let minimumWindows = 3
    private static let minimumShare = 0.25

    private let line: EchoLine
    private let windows: [EchoWindow]

    init?(_ windows: [EchoWindow]) {
        let sharp = windows.filter(\.isSharp)
        var kept = Self.largestCluster(of: sharp)
        guard kept.count >= Self.minimumWindows else { return nil }
        var line = EchoLine(through: kept)
        for _ in 0..<10 {
            let near = sharp.filter { line.distance(to: $0) <= Self.tolerance }
            let distances = near.map(line.distance).sorted()
            guard let median = distances.dropFirst(distances.count / 2).first else { break }
            let closest = near.filter { line.distance(to: $0) <= max(1, 3 * median) }
            guard closest.count >= Self.minimumWindows, closest != kept else { break }
            kept = closest
            line = EchoLine(through: kept)
        }
        guard let first = kept.map(\.center).min(), line.lag(at: first) >= 0 else { return nil }
        self.line = line
        self.windows = windows
    }

    var lag: Double { line.lag }
    var drift: Double { line.drift }

    func slices(of count: Int) -> [EchoSlice] {
        let ranges = stride(from: 0, to: count, by: EchoRemover.sliceLength).map { start in
            start..<min(start + EchoRemover.sliceLength, count)
        }
        let verdicts = ranges.map(hasEcho)
        let first = verdicts.compactMap(\.self).first ?? false
        var last: Bool?
        return zip(ranges, verdicts).map { range, verdict in
            let slice = EchoSlice(
                range: range, isCleaned: verdict ?? last ?? first, warmsUp: verdict == true && last != true)
            last = verdict ?? last
            return slice
        }
    }

    private func hasEcho(in slice: Range<Int>) -> Bool? {
        let active = windows.filter { slice.contains(Int($0.center)) }
        let echoes = active.count { $0.isSharp && line.distance(to: $0) <= Self.tolerance }
        guard Double(echoes) >= Self.minimumShare * Double(active.count) else { return false }
        return echoes >= Self.minimumWindows ? true : nil
    }

    private static func largestCluster(of windows: [EchoWindow]) -> [EchoWindow] {
        let sorted = windows.sorted { $0.lag < $1.lag }
        var largest = 0..<0
        var end = 0
        for start in sorted.indices {
            while end < sorted.count, sorted[end].lag <= sorted[start].lag + tolerance { end += 1 }
            if end - start > largest.count { largest = start..<end }
        }
        return Array(sorted[largest])
    }
}

private struct EchoLine {
    let lag: Double
    let drift: Double

    init(through windows: [EchoWindow]) {
        let count = Double(windows.count)
        let meanCenter = windows.reduce(0) { $0 + $1.center } / count
        let meanLag = windows.reduce(0) { $0 + $1.lag } / count
        let variance = windows.reduce(0) { $0 + ($1.center - meanCenter) * ($1.center - meanCenter) }
        let covariance = windows.reduce(0) { $0 + ($1.center - meanCenter) * ($1.lag - meanLag) }
        drift = variance > 0 ? covariance / variance : 0
        lag = meanLag - drift * meanCenter
    }

    func lag(at center: Double) -> Double { lag + drift * center }

    func distance(to window: EchoWindow) -> Double { abs(window.lag - lag(at: window.center)) }
}

final class EchoAligner {
    private static let length = 2 * EchoRemover.sampleRate
    private static let hop = EchoRemover.sampleRate
    private static let earliestLag = -EchoRemover.sampleRate / 5
    private static let latestLag = EchoRemover.sampleRate * 2 / 5
    private static let minimumCallPower: Float = powf(10, -4.5)
    private static let minimumSharpness: Float = 8
    private static let log2Count = 17
    private static let count = 1 << log2Count

    private let fft: RealFFT
    private let frame = FloatBuffer(count: count)
    private let callSpectrum = PackedSpectrum(count: count / 2)
    private let microphoneSpectrum = PackedSpectrum(count: count / 2)
    private let crossSpectrum = PackedSpectrum(count: count / 2)
    private let magnitude = FloatBuffer(count: count / 2)

    init() throws {
        fft = try RealFFT(log2Count: Self.log2Count)
    }

    func windows(microphone: SampleWindow, call: SampleWindow) throws -> [EchoWindow] {
        var microphone = microphone
        var call = call
        let last = microphone.count - Self.length - Self.latestLag
        return try stride(from: 0, through: last, by: Self.hop).compactMap { start in
            let end = start + Self.length
            let played = try call.samples(in: start..<end)
            let captured = try microphone.samples(in: start + Self.earliestLag..<end + Self.latestLag)
            guard vDSP.meanSquare(played) > Self.minimumCallPower else { return nil }
            let peak = peak(of: played, in: captured)
            return EchoWindow(
                center: Double(start) + Double(Self.length) / 2, lag: peak.lag,
                isSharp: peak.sharpness >= Self.minimumSharpness)
        }
    }

    private func peak(of played: [Float], in captured: [Float]) -> (lag: Double, sharpness: Float) {
        transform(played, into: callSpectrum)
        transform(captured, into: microphoneSpectrum)
        whitenCrossSpectrum()
        fft.inverse(crossSpectrum, into: frame)

        let lastIndex = Self.latestLag - Self.earliestLag
        let correlation = UnsafeBufferPointer(start: frame.pointer, count: lastIndex + 1)
        let (position, highest) = vDSP.indexOfMaximum(correlation)
        let level = vDSP.rootMeanSquare(correlation)
        let index = Int(position)
        let lag = Double(index + Self.earliestLag)
        guard index > 0, index < lastIndex, level > 0 else { return (lag, 0) }

        let left = correlation[index - 1]
        let right = correlation[index + 1]
        let curvature = left - 2 * highest + right
        let offset = curvature < 0 ? 0.5 * (left - right) / curvature : 0
        return (lag + Double(offset), highest / level)
    }

    private func transform(_ samples: [Float], into spectrum: PackedSpectrum) {
        vDSP_vclr(frame.pointer, 1, vDSP_Length(Self.count))
        frame.fill(samples)
        fft.forward(frame, into: spectrum)
    }

    private func whitenCrossSpectrum() {
        let half = vDSP_Length(Self.count / 2)
        let lowest = callSpectrum.real.pointer[0] * microphoneSpectrum.real.pointer[0]
        let highest = callSpectrum.imaginary.pointer[0] * microphoneSpectrum.imaginary.pointer[0]
        var played = callSpectrum.split
        var captured = microphoneSpectrum.split
        var product = crossSpectrum.split
        vDSP_zvcmul(&played, 1, &captured, 1, &product, 1, half)
        vDSP_zvabs(&product, 1, magnitude.pointer, 1, half)
        var epsilon: Float = 1e-12
        vDSP_vsadd(magnitude.pointer, 1, &epsilon, magnitude.pointer, 1, half)
        vDSP_zrvdiv(&product, 1, magnitude.pointer, 1, &product, 1, half)
        crossSpectrum.real.pointer[0] = lowest >= 0 ? 1 : -1
        crossSpectrum.imaginary.pointer[0] = highest >= 0 ? 1 : -1
    }
}
