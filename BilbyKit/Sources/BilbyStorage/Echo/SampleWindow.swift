struct SampleWindow {
    typealias Read = (Range<Int>) throws -> [Float]

    let count: Int
    private let blockSize: Int
    private let read: Read
    private var loaded: [Float] = []
    private var loadedStart = 0

    init(count: Int, blockSize: Int, read: @escaping Read) {
        self.count = count
        self.blockSize = blockSize
        self.read = read
    }

    private var loadedEnd: Int { loadedStart + loaded.count }

    mutating func samples(in range: Range<Int>) throws -> [Float] {
        while loadedEnd < min(range.upperBound, count) {
            try loadBlock(keepingFrom: range.lowerBound)
        }
        let known = range.clamped(to: loadedStart..<loadedEnd)
        guard !known.isEmpty else { return [Float](repeating: 0, count: range.count) }
        return [Float](repeating: 0, count: known.lowerBound - range.lowerBound)
            + loaded[known.lowerBound - loadedStart..<known.upperBound - loadedStart]
            + [Float](repeating: 0, count: range.upperBound - known.upperBound)
    }

    private mutating func loadBlock(keepingFrom start: Int) throws {
        try Task.checkCancellation()
        let unused = min(max(0, start - loadedStart), loaded.count)
        loaded.removeFirst(unused)
        loadedStart += unused

        let block = loadedEnd..<min(loadedEnd + blockSize, count)
        let samples = try read(block)
        guard samples.count == block.count else { throw EchoError.incompleteBlock }
        loaded += samples
    }
}
