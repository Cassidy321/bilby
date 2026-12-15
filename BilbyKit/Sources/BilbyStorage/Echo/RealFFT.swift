import Accelerate

final class FloatBuffer {
    let count: Int
    let pointer: UnsafeMutablePointer<Float>

    init(count: Int) {
        self.count = count
        pointer = .allocate(capacity: count)
        pointer.initialize(repeating: 0, count: count)
    }

    deinit { pointer.deallocate() }

    func fill(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            pointer.update(from: base, count: min(samples.count, count))
        }
    }
}

struct PackedSpectrum {
    let real: FloatBuffer
    let imaginary: FloatBuffer

    init(count: Int) {
        real = FloatBuffer(count: count)
        imaginary = FloatBuffer(count: count)
    }

    var split: DSPSplitComplex { DSPSplitComplex(realp: real.pointer, imagp: imaginary.pointer) }
}

final class RealFFT {
    private let count: Int
    private let log2Count: vDSP_Length
    private let setup: FFTSetup

    init(log2Count: Int) throws {
        guard let setup = vDSP_create_fftsetup(vDSP_Length(log2Count), FFTRadix(kFFTRadix2)) else {
            throw EchoError.noFourierTransform
        }
        self.setup = setup
        self.log2Count = vDSP_Length(log2Count)
        count = 1 << log2Count
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func forward(_ input: FloatBuffer, into spectrum: PackedSpectrum) {
        var split = spectrum.split
        input.pointer.withMemoryRebound(to: DSPComplex.self, capacity: count / 2) { complex in
            vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(count / 2))
        }
        vDSP_fft_zrip(setup, &split, 1, log2Count, FFTDirection(kFFTDirection_Forward))
    }

    func inverse(_ spectrum: PackedSpectrum, into output: FloatBuffer) {
        var split = spectrum.split
        vDSP_fft_zrip(setup, &split, 1, log2Count, FFTDirection(kFFTDirection_Inverse))
        output.pointer.withMemoryRebound(to: DSPComplex.self, capacity: count / 2) { complex in
            vDSP_ztoc(&split, 1, complex, 2, vDSP_Length(count / 2))
        }
    }
}
