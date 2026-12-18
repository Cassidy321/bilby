import BilbyEngines
import Foundation
import Observation

@MainActor
@Observable
final class MeetingJob {
    enum Work: Equatable {
        case importing
        case assembling
        case transcribing
    }

    enum Step: Equatable {
        case importing(Double)
        case assembling(Double)
        case queued
        case preparing(Double)
        case uploading(sent: Int64, chunk: Int, plan: UploadPlan)
        case transcribing(since: Date, chunk: Int, plan: UploadPlan)
        case preparingCall(Double)
        case uploadingCall([TrackUpload])
        case transcribingCall(since: Date, [TrackUpload])
    }

    static let assemblyWeight = 0.6

    let id: UUID
    let turn: Int
    let source: URL?
    var engineID: UUID?
    var step: Step {
        didSet {
            switch step {
            case .uploading, .uploadingCall: prepared = 0
            default: break
            }
        }
    }
    private(set) var work: Work
    private var prepared = 0.0
    @ObservationIgnored var isTranscriptionAnnounced = false
    var isSaving = false
    @ObservationIgnored var task: Task<Void, Never>?

    init(id: UUID, turn: Int, engineID: UUID?, importing source: URL? = nil, needsAssembly: Bool = false) {
        self.id = id
        self.turn = turn
        self.engineID = engineID
        self.source = source
        step = source != nil ? .importing(0) : needsAssembly ? .assembling(0) : .queued
        work = source != nil ? .importing : needsAssembly ? .assembling : .transcribing
    }

    var isImporting: Bool { work == .importing }

    var isOnlyAssembling: Bool { work == .assembling && engineID == nil }

    var share: Double? {
        switch step {
        case .importing(let done): done
        case .assembling(let done): engineID == nil ? done : done * Self.assemblyWeight
        case .preparing(let done), .preparingCall(let done): prepared + done * (1 - prepared)
        case .uploading(let sent, _, let plan): plan.total > 0 ? Double(sent) / Double(plan.total) : 0
        case .uploadingCall(let tracks):
            tracks.leaving.total > 0 ? Double(tracks.leaving.sent) / Double(tracks.leaving.total) : 0
        case .queued, .transcribing, .transcribingCall: nil
        }
    }

    func audioIsReady() {
        if work == .assembling { prepared = Self.assemblyWeight }
        work = .transcribing
        step = .queued
        task = nil
    }
}

extension [TrackUpload] {
    var leaving: [TrackUpload] { filter { !$0.isReceived } }
    var sent: Int64 { reduce(0) { $0 + $1.sent } }
    var total: Int64 { reduce(0) { $0 + $1.plan.total } }
}
