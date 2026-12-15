import BilbyCore
import Foundation
import os

struct EngineRequest: Hashable, Sendable {
    let baseURL: URL
    let model: String
    let parameters: [Parameter]

    init(_ endpoint: Endpoint) {
        baseURL = endpoint.account.baseURL
        model = endpoint.engine.model
        parameters = endpoint.engine.parameters
    }
}

final class ReceivedAnswers: Sendable {
    private struct Entry {
        let request: EngineRequest
        var answers: [Recording.Track: TrackAnswer] = [:]
    }

    private let entries = OSAllocatedUnfairLock(initialState: [UUID: Entry]())

    func answers(for id: UUID, to request: EngineRequest) -> [Recording.Track: TrackAnswer] {
        entries.withLock { entries in
            guard let entry = entries[id], entry.request == request else {
                entries[id] = nil
                return [:]
            }
            return entry.answers
        }
    }

    func hasAnswers(for id: UUID) -> Bool {
        entries.withLock { $0[id] != nil }
    }

    func keep(_ answer: TrackAnswer, for id: UUID, to request: EngineRequest) {
        entries.withLock { $0[id, default: Entry(request: request)].answers[answer.track] = answer }
    }

    func forget(_ id: UUID) {
        entries.withLock { $0[id] = nil }
    }
}
