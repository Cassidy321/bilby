import BilbyEngines
import Foundation
import Observation

@MainActor
@Observable
final class MeetingJob {
    enum Step: Equatable {
        case importing(Double)
        case queued
        case preparing(Double)
        case uploading(sent: Int64, chunk: Int, plan: UploadPlan)
        case transcribing(since: Date, chunk: Int, plan: UploadPlan)
        case preparingCall(Double)
        case uploadingCall([TrackUpload])
        case transcribingCall(since: Date, [TrackUpload])
    }

    let id: UUID
    let turn: Int
    let source: URL?
    var engineID: UUID?
    var step: Step
    private(set) var isImporting: Bool
    @ObservationIgnored var isTranscriptionAnnounced = false
    @ObservationIgnored var task: Task<Void, Never>?

    init(id: UUID, turn: Int, engineID: UUID?, importing source: URL? = nil) {
        self.id = id
        self.turn = turn
        self.engineID = engineID
        self.source = source
        step = source == nil ? .queued : .importing(0)
        isImporting = source != nil
    }

    func imported() {
        isImporting = false
        step = .queued
        task = nil
    }
}
