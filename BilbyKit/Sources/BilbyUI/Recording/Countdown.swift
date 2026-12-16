import Foundation

@MainActor
final class Countdown {
    private let tools: RecordingTools
    private let show: (Int) -> Void
    private let end: () -> Void
    private var left: Duration
    private var deadline: ContinuousClock.Instant?
    private var running: Task<Void, Never>?

    init(of length: Duration, tools: RecordingTools, show: @escaping (Int) -> Void, end: @escaping () -> Void) {
        left = length
        self.tools = tools
        self.show = show
        self.end = end
        run()
    }

    func hold() {
        guard let deadline else { return }
        left = tools.now().duration(to: deadline)
        cancel()
    }

    func run() {
        guard running == nil else { return }
        let deadline = tools.now() + left
        self.deadline = deadline
        running = Task {
            while !Task.isCancelled {
                let left = tools.now().duration(to: deadline)
                guard left > .zero else { return end() }
                let seconds = Int((left / .seconds(1)).rounded(.up))
                show(seconds)
                try? await tools.sleep(left - .seconds(seconds - 1))
            }
        }
    }

    func cancel() {
        running?.cancel()
        running = nil
        deadline = nil
    }
}
