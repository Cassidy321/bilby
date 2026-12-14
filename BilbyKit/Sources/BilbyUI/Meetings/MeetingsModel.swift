import AppKit
import BilbyCore
import BilbyEngines
import BilbyStorage
import Foundation
import Observation
import os

struct RefusedImport: Hashable {
    let fileName: String
    let failure: ImportFailure
}

@MainActor
@Observable
public final class MeetingsModel {
    typealias Announce = (String, NSAccessibilityPriorityLevel) -> Void

    static let transcriptionSlots = 2
    static let copiedFeedback = Duration.seconds(1.5)
    static let importSlots = max(4, ProcessInfo.processInfo.activeProcessorCount)

    private(set) var isLoaded = false
    private(set) var meetings: [Meeting] = []
    private(set) var deleted: [Meeting] = []
    private(set) var today = Date.now
    private(set) var section: SidebarSection = .meetings
    private(set) var jobs: [UUID: MeetingJob] = [:]
    private(set) var refusedImports: [RefusedImport] = []
    private(set) var retryDates: [UUID: Date] = [:]
    private(set) var reading: Reading?
    private(set) var copiedID: UUID?
    private(set) var renamingID: UUID?
    private(set) var listFocusRequests = 0
    var selectedID: UUID?
    var deletedSelectionID: UUID?
    var hover: FileHover?
    var failure: String?
    @ObservationIgnored var pasteboard = NSPasteboard.general
    @ObservationIgnored weak var undoManager: UndoManager?

    let engines: EnginesModel
    let store: MeetingStore
    private let importer: MeetingImporter
    private let transcriber: Transcriber
    let announce: Announce
    private var turns = 0
    private var loading: Task<Void, Never>?
    private var diskWork: [UUID: Task<Void, Never>] = [:]
    private var undoTargets: [UUID: UndoTarget] = [:]
    private var dayObserver: (any NSObjectProtocol)?
    private var activity: (any NSObjectProtocol)?
    private var copyFeedback: Task<Void, Never>?
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "meetings")

    init(engines: EnginesModel, transcriber: Transcriber, announce: @escaping Announce) {
        self.engines = engines
        self.transcriber = transcriber
        self.announce = announce
        store = transcriber.store
        importer = MeetingImporter(store: transcriber.store)
    }

    public convenience init(engines: EnginesModel, store: MeetingStore = MeetingStore()) {
        self.init(engines: engines, transcriber: Transcriber(store: store)) { text, priority in
            VoiceOver.say(text, priority: priority)
        }
    }

    var selected: Meeting? { meeting(selectedID) }

    var selectedDeleted: Meeting? { deletedMeeting(deletedSelectionID) }

    var shownMeeting: Meeting? { section == .recentlyDeleted ? selectedDeleted : selected }

    var sections: [SidebarSection] { deleted.isEmpty ? [.meetings] : SidebarSection.allCases }

    func meeting(_ id: UUID?) -> Meeting? {
        meetings.first { $0.id == id }
    }

    func deletedMeeting(_ id: UUID?) -> Meeting? {
        deleted.first { $0.id == id }
    }

    func show(_ section: SidebarSection) {
        guard sections.contains(section) else { return }
        self.section = section
        if section == .recentlyDeleted, selectedDeleted == nil { deletedSelectionID = deleted.first?.id }
    }

    public func load() async {
        if let loading { return await loading.value }
        let task = Task { await read() }
        loading = task
        await task.value
    }

    private func read() async {
        await transcriber.removeLeftovers()
        do {
            try await store.discardIncompleteImports()
            try await store.resetInterruptedTranscriptions()
        } catch {
            logger.error("Meetings not restored: \(error)")
        }
        do {
            meetings = (meetings + (try await store.meetings())).sorted(by: Meeting.newestFirst)
            if selectedID == nil { selectedID = meetings.first?.id }
        } catch {
            logger.error("Meetings unreadable: \(error)")
            failure = localized("Bilby couldn’t read your meetings: \(error.localizedDescription)")
        }
        do {
            try await store.recentlyDeleted().forEach(insertDeleted)
        } catch {
            logger.error("Recently deleted meetings unreadable: \(error)")
        }
        isLoaded = true
        eraseExpired()
        followDays()
    }

    private func followDays() {
        guard dayObserver == nil else { return }
        dayObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dayChanged() }
        }
    }

    private func dayChanged() {
        today = .now
        eraseExpired(now: today)
    }

    @discardableResult
    func importFiles(_ files: [URL], at date: Date = .now) -> [UUID] {
        let drafts = files.filter(MediaFile.isReadable)
            .map { (file: $0, meeting: MeetingImporter.meeting(for: $0, at: date)) }
            .sorted { Meeting.newestFirst($0.meeting, $1.meeting) }
        guard let first = drafts.first else { return [] }
        let engineID = engines.defaultEngine?.id
        for draft in drafts {
            jobs[draft.meeting.id] = MeetingJob(
                id: draft.meeting.id, turn: nextTurn(), engineID: engineID, importing: draft.file)
        }
        meetings = (drafts.map(\.meeting) + meetings).sorted(by: Meeting.newestFirst)
        selectedID = first.meeting.id
        section = .meetings
        announce(
            drafts.count == 1
                ? localized("Importing \(first.meeting.title)") : localized("Importing \(drafts.count) files"), .medium)
        startWaitingJobs()
        return drafts.map(\.meeting.id)
    }

    func transcribe(_ ids: [UUID], with engine: Engine?) {
        guard let engine else { return }
        for id in ids {
            if let job = jobs[id] {
                if job.isImporting, job.engineID == nil { job.engineID = engine.id }
            } else if let meeting = meeting(id), canTranscribe(meeting) {
                jobs[id] = MeetingJob(id: id, turn: nextTurn(), engineID: engine.id)
                retryDates[id] = nil
            }
        }
        startWaitingJobs()
    }

    func perform(_ action: StatusCard.Action, on id: UUID, navigation: AppNavigation) {
        switch action {
        case .cancel, .cancelImport: cancel(id)
        case .transcribe, .retry: transcribe([id], with: engines.defaultEngine)
        case .retranscribe: retranscribe(id, navigation: navigation)
        case .addEngine: navigation.addEngine(toTranscribe: [id])
        }
    }

    func retranscribe(_ id: UUID, navigation: AppNavigation) {
        guard let meeting = meeting(id), canRetranscribe(meeting) else { return }
        guard let engine = engines.defaultEngine else {
            if engines.isLoaded, engines.settings.engines.isEmpty, !engines.settings.isReadOnly {
                navigation.addEngine(toTranscribe: [id])
            }
            return
        }
        transcribe([id], with: engine)
    }

    func importFiles(_ files: [URL], navigation: AppNavigation) {
        let ids = importFiles(files)
        guard !ids.isEmpty, engines.isLoaded, engines.settings.engines.isEmpty, !engines.settings.isReadOnly else {
            return
        }
        navigation.addEngine(toTranscribe: ids)
    }

    func canTranscribe(_ meeting: Meeting) -> Bool {
        jobs[meeting.id] == nil && !meeting.isReadOnly && reading(of: meeting.id) != .newer
    }

    func canRetranscribe(_ meeting: Meeting) -> Bool {
        canTranscribe(meeting) && hasTranscript(meeting)
    }

    func cancel(_ id: UUID) {
        guard let job = jobs[id], let meeting = meeting(id) else { return }
        stop(job)
        if job.isImporting {
            remove(id)
            announce(localized("Import cancelled: \(meeting.title)"), .medium)
        } else {
            announce(localized("Transcription cancelled. The audio is kept."), .medium)
        }
        startWaitingJobs()
    }

    func remove(_ engine: Engine) {
        for job in jobs(using: engine) {
            if job.isImporting {
                job.engineID = nil
            } else {
                stop(job)
            }
        }
        engines.remove(engine)
        startWaitingJobs()
    }

    func canRename(_ meeting: Meeting) -> Bool {
        !meeting.isReadOnly && !meeting.isDeleted
    }

    func startRenaming(_ id: UUID) {
        guard let meeting = meeting(id), canRename(meeting) else { return }
        selectedID = id
        renamingID = id
    }

    func endRenaming(_ id: UUID, keeping typed: String?) {
        guard renamingID == id else { return }
        renamingID = nil
        if let typed { rename(id, to: typed) }
    }

    func rename(_ id: UUID, to typed: String) {
        guard let meeting = meeting(id), canRename(meeting) else { return }
        let title = MeetingTitle.cleaned(typed)
        let previous = meeting.title
        guard !title.isEmpty, title != previous else { return }
        setTitle(title, of: id)
        registerUndo(localized("Rename"), for: id) { $0.rename(id, to: previous) }
        guard jobs[id]?.isImporting != true else { return }
        saveTitle(title, of: id, revertingTo: previous)
    }

    private func saveTitle(_ title: String, of id: UUID, revertingTo previous: String) {
        onDisk(id) { [store] in
            do {
                try await store.update(id) { $0.title = title }
            } catch {
                self.logger.error("Title not saved: \(String(describing: type(of: error)), privacy: .public)")
                guard self.meeting(id)?.title == title else { return }
                let kept = (try? await store.meeting(id))?.title ?? previous
                guard self.meeting(id)?.title == title else { return }
                self.setTitle(kept, of: id)
                self.failure = localized("Bilby couldn’t rename “\(kept)”: \(error.localizedDescription)")
            }
        }
    }

    func moveToTrash(_ id: UUID, at date: Date = .now) {
        moveToTrash(id, at: date, undoName: localized("Delete"))
    }

    func putBack(_ id: UUID) {
        guard let meeting = deletedMeeting(id) else { return }
        putBack(meeting, reimporting: nil, undoName: localized("Recover"))
        listFocusRequests += 1
    }

    func putBackAll() {
        let recovered = deleted
        guard let first = recovered.first else { return }
        for meeting in recovered.reversed() {
            putBack(meeting, reimporting: nil, undoName: localized("Recover All"), announces: false)
        }
        announce(
            recovered.count == 1
                ? localized("\(first.title) recovered") : localized("\(recovered.count) meetings recovered"), .high)
    }

    func erase(_ ids: [UUID]) {
        let wanted = Set(ids)
        let erased = deleted.filter { wanted.contains($0.id) }
        guard let first = erased.first else { return }
        eraseFromDisk(erased)
        listFocusRequests += 1
        announce(
            erased.count == 1
                ? localized("\(first.title) deleted forever")
                : localized("\(erased.count) meetings deleted forever"), .high)
    }

    func eraseExpired(now: Date = .now) {
        eraseFromDisk(deleted.filter { $0.deletedAt.map { RecentlyDeleted.isExpired($0, now: now) } == true })
    }

    private func moveToTrash(_ id: UUID, at date: Date, undoName: String) {
        guard meeting(id) != nil else { return }
        if renamingID == id { renamingID = nil }
        let job = jobs[id]
        let source = job?.isImporting == true ? job?.source : nil
        if let job { stop(job) }
        guard let meeting = meeting(id) else { return }
        remove(id)
        retryDates[id] = nil
        if copiedID == id { copiedID = nil }
        if reading?.id == id { reading = nil }
        listFocusRequests += 1
        registerUndo(undoName, for: id) { $0.putBack(meeting, reimporting: source, undoName: undoName) }
        guard source == nil else {
            announce(localized("Import cancelled: \(meeting.title)"), .high)
            startWaitingJobs()
            return
        }
        var trashed = meeting
        trashed.deletedAt = BilbyJSON.wholeSeconds(date)
        insertDeleted(trashed)
        announce(
            job == nil
                ? localized("\(meeting.title) moved to Recently Deleted")
                : localized("\(meeting.title) moved to Recently Deleted. Transcription cancelled."), .high)
        onDisk(id) { [store] in
            do {
                try await store.moveToTrash(id, at: date)
            } catch {
                self.notTrashed(meeting, error)
            }
        }
        startWaitingJobs()
    }

    private func notTrashed(_ meeting: Meeting, _ error: any Error) {
        logger.error("Meeting not deleted: \(String(describing: type(of: error)), privacy: .public)")
        guard self.meeting(meeting.id) == nil else { return }
        removeDeleted(meeting.id)
        insert(meeting)
        failure = localized("Bilby couldn’t delete “\(meeting.title)”: \(error.localizedDescription)")
    }

    private func putBack(_ meeting: Meeting, reimporting source: URL?, undoName: String, announces: Bool = true) {
        guard self.meeting(meeting.id) == nil else { return }
        let trashed = deletedMeeting(meeting.id)
        var restored = meeting
        restored.deletedAt = nil
        removeDeleted(meeting.id)
        if source != nil { restored.duration = 0 }
        insert(restored)
        if let source {
            jobs[meeting.id] = MeetingJob(
                id: meeting.id, turn: nextTurn(), engineID: engines.defaultEngine?.id, importing: source)
        }
        selectedID = meeting.id
        if announces { announce(localized("\(meeting.title) recovered"), .high) }
        registerUndo(undoName, for: meeting.id) { $0.moveToTrash(meeting.id, at: .now, undoName: undoName) }
        if source == nil {
            restoreFolder(of: restored, trashed: trashed)
        } else {
            startWaitingJobs()
        }
    }

    private func restoreFolder(of meeting: Meeting, trashed: Meeting?) {
        onDisk(meeting.id) { [store] in
            do {
                let restored = try await store.putBack(meeting.id)
                self.replace(restored)
                if let title = self.meeting(meeting.id)?.title, title != restored.title {
                    self.saveTitle(title, of: meeting.id, revertingTo: restored.title)
                }
            } catch {
                self.notPutBack(meeting, trashed: trashed, error)
            }
        }
    }

    private func notPutBack(_ meeting: Meeting, trashed: Meeting?, _ error: any Error) {
        logger.error("Meeting not put back: \(String(describing: type(of: error)), privacy: .public)")
        guard self.meeting(meeting.id) != nil else { return }
        remove(meeting.id)
        if let trashed, error as? MeetingStoreError != .notFound(meeting.id) { insertDeleted(trashed) }
        failure = localized("Bilby couldn’t recover “\(meeting.title)”: \(error.localizedDescription)")
    }

    private func eraseFromDisk(_ erased: [Meeting]) {
        for meeting in erased {
            removeDeleted(meeting.id)
            forgetUndo(of: meeting.id)
            if reading?.id == meeting.id { reading = nil }
            onDisk(meeting.id) { [store] in
                do {
                    try await store.erase(meeting.id)
                } catch {
                    self.notErased(meeting, error)
                }
            }
        }
    }

    private func notErased(_ meeting: Meeting, _ error: any Error) {
        logger.error("Meeting not erased: \(String(describing: type(of: error)), privacy: .public)")
        insertDeleted(meeting)
        failure = localized("Bilby couldn’t delete “\(meeting.title)”: \(error.localizedDescription)")
    }

    private final class UndoTarget {}

    private func registerUndo(
        _ name: String, for id: UUID, _ action: @escaping @MainActor (MeetingsModel) -> Void
    ) {
        guard let undoManager else { return }
        let target = undoTargets[id] ?? UndoTarget()
        undoTargets[id] = target
        undoManager.registerUndo(withTarget: target) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
        undoManager.setActionName(name)
    }

    private func forgetUndo(of id: UUID) {
        guard let target = undoTargets.removeValue(forKey: id) else { return }
        undoManager?.removeAllActions(withTarget: target)
    }

    func jobs(using engine: Engine) -> [MeetingJob] {
        jobs.values.filter { $0.engineID == engine.id }
    }

    func dismissRefusedImports(_ shown: [RefusedImport]) {
        refusedImports.removeAll(where: shown.contains)
    }

    func show(_ reading: Reading) {
        self.reading = reading
    }

    func showCopied(_ id: UUID) {
        copiedID = id
        copyFeedback?.cancel()
        copyFeedback = Task {
            try? await Task.sleep(for: Self.copiedFeedback)
            guard !Task.isCancelled else { return }
            copiedID = nil
        }
    }

    private func nextTurn() -> Int {
        turns += 1
        return turns
    }

    private func stop(_ job: MeetingJob) {
        jobs.removeValue(forKey: job.id)
        let task = job.task
        task?.cancel()
        guard !job.isImporting else {
            if let task { onDisk(job.id) { await task.value } }
            return
        }
        setStatus(TranscriptionStatus(state: .none), of: job.id)
        onDisk(job.id) { [store] in
            await task?.value
            let stored = try? await store.update(job.id) { meeting in
                meeting.transcription = meeting.transcription.replaced(by: TranscriptionStatus(state: .none))
            }
            if let stored { self.replace(stored) }
        }
    }

    func diskWorkDone(for id: UUID) async {
        await diskWork[id]?.value
    }

    @discardableResult
    private func onDisk(_ id: UUID, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = diskWork[id]
        let task = Task {
            await previous?.value
            await work()
        }
        diskWork[id] = task
        return task
    }

    private func remove(_ id: UUID) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        meetings.remove(at: index)
        if selectedID == id {
            selectedID = meetings.isEmpty ? nil : meetings[min(index, meetings.count - 1)].id
        }
    }

    private func insert(_ meeting: Meeting) {
        guard self.meeting(meeting.id) == nil else { return }
        meetings.append(meeting)
        meetings.sort(by: Meeting.newestFirst)
    }

    private func removeDeleted(_ id: UUID) {
        guard let index = deleted.firstIndex(where: { $0.id == id }) else { return }
        deleted.remove(at: index)
        if deletedSelectionID == id {
            deletedSelectionID = deleted.isEmpty ? nil : deleted[min(index, deleted.count - 1)].id
        }
        guard deleted.isEmpty, section == .recentlyDeleted else { return }
        section = .meetings
        listFocusRequests += 1
    }

    private func insertDeleted(_ meeting: Meeting) {
        guard deletedMeeting(meeting.id) == nil else { return }
        deleted.append(meeting)
        deleted.sort(by: Meeting.lastDeletedFirst)
    }

    private func replace(_ meeting: Meeting) {
        guard let index = meetings.firstIndex(where: { $0.id == meeting.id }) else { return }
        var replaced = meeting
        replaced.title = meetings[index].title
        meetings[index] = replaced
    }

    private func setTitle(_ title: String, of id: UUID) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        meetings[index].title = title
        meetings.sort(by: Meeting.newestFirst)
    }

    private func setStatus(_ status: TranscriptionStatus, of id: UUID) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        meetings[index].transcription = meetings[index].transcription.replaced(by: status)
    }

    private func startWaitingJobs() {
        let byTurn = jobs.values.sorted { $0.turn < $1.turn }
        let started = byTurn.filter { $0.task != nil }
        var importSlots = Self.importSlots - started.filter(\.isImporting).count
        var transcriptionSlots = Self.transcriptionSlots - started.filter { !$0.isImporting }.count
        for job in byTurn where job.task == nil {
            if job.isImporting, let source = job.source {
                guard importSlots > 0 else { continue }
                importSlots -= 1
                let previous = diskWork[job.id]
                job.task = Task(priority: .utility) {
                    await previous?.value
                    await runImport(job, of: source)
                }
            } else if let engineID = job.engineID, transcriptionSlots > 0 {
                transcriptionSlots -= 1
                job.step = .preparing(0)
                let previous = diskWork[job.id]
                job.task = Task {
                    await previous?.value
                    await runTranscription(job, with: engineID)
                }
            }
        }
        stayAwakeWhileBusy()
    }

    private func stayAwakeWhileBusy() {
        if jobs.isEmpty {
            activity.map(ProcessInfo.processInfo.endActivity)
            activity = nil
        } else if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Transcribing")
        }
    }

    private func isCurrent(_ job: MeetingJob) -> Bool {
        jobs[job.id] === job
    }

    private func runImport(_ job: MeetingJob, of file: URL) async {
        await load()
        guard !Task.isCancelled, let draft = meeting(job.id) else { return }
        do {
            let imported = try await reporting { (event: ImportEvent) in
                self.show(event, of: job)
            } work: { [importer] events in
                try await importer.importAudio(
                    from: file, into: draft, measured: { events.yield(.measured($0)) },
                    progress: { events.yield(.progress($0)) })
            }
            guard isCurrent(job) else {
                try? await store.remove(job.id)
                return
            }
            replace(imported)
            finishImport(job)
            if let title = meeting(job.id)?.title, title != imported.title {
                saveTitle(title, of: job.id, revertingTo: imported.title)
            }
        } catch {
            guard isCurrent(job) else { return }
            logger.error("Import failed: \(error)")
            jobs.removeValue(forKey: job.id)
            remove(job.id)
            refusedImports.append(RefusedImport(fileName: file.lastPathComponent, failure: ImportFailure(error)))
        }
        startWaitingJobs()
    }

    private func show(_ event: ImportEvent, of job: MeetingJob) {
        guard isCurrent(job) else { return }
        switch event {
        case .measured(let meeting): replace(meeting)
        case .progress(let done): job.step = .importing(done)
        }
    }

    private func finishImport(_ job: MeetingJob) {
        job.imported()
        if job.engineID == nil { jobs.removeValue(forKey: job.id) }
    }

    private func runTranscription(_ job: MeetingJob, with engineID: UUID) async {
        guard !Task.isCancelled, let meeting = meeting(job.id) else { return }
        var endpoint: Endpoint?
        do {
            let target = try await engines.endpoint(for: engineID)
            endpoint = target
            let done = try await reporting { (phase: TranscriptionPhase) in
                self.show(phase, of: job, engine: target.engine)
            } work: { [transcriber] phases in
                try await transcriber.transcribe(meeting, with: target) { phases.yield($0) }
            }
            replace(done)
            learn(from: done, endpoint: target)
            if isCurrent(job), let title = self.meeting(job.id)?.title {
                announce(localized("\(title): transcript ready"), .medium)
            }
        } catch {
            fail(job, with: error, endpoint: endpoint)
        }
        if isCurrent(job) { jobs.removeValue(forKey: job.id) }
        startWaitingJobs()
    }

    private func show(_ phase: TranscriptionPhase, of job: MeetingJob, engine: Engine) {
        guard isCurrent(job), let title = meeting(job.id)?.title else { return }
        switch phase {
        case .preparing(let done):
            job.step = .preparing(done)
        case .uploading(let sent, let chunk, let plan):
            if chunk == 1, case .preparing = job.step {
                announce(localized("\(title): uploading to \(engine.name)"), .medium)
            }
            job.step = .uploading(sent: sent, chunk: chunk, plan: plan)
        case .transcribing(let chunk, let plan):
            if chunk == 1 { announce(localized("\(title): transcription in progress"), .medium) }
            job.step = .transcribing(since: .now, chunk: chunk, plan: plan)
        }
    }

    private func learn(from meeting: Meeting, endpoint: Endpoint) {
        guard let result = meeting.transcription.result else { return }
        let separated = engines.separatesVoices(endpoint.engine)
        engines.learn(.answered(timing: result.timing, speakers: result.voices != nil || separated), from: endpoint)
    }

    private func fail(_ job: MeetingJob, with error: any Error, endpoint: Endpoint?) {
        guard isCurrent(job) else { return }
        if error is CancellationError || error is EngineRegistryError {
            setStatus(TranscriptionStatus(state: .none), of: job.id)
            return
        }
        let failure = TranscriptionStatus.failed(error, engineID: nil).error?.rawValue ?? ""
        logger.error("Transcription failed: \(failure, privacy: .public)")
        setStatus(.failed(error, engineID: job.engineID), of: job.id)
        if let endpoint, let error = error as? EngineError {
            retryDates[job.id] = error.retryAfter.map(Date.now.addingTimeInterval)
            if error.failure == .unauthorized {
                engines.learn(.failed(.unauthorized, status: error.status), from: endpoint)
            }
        }
        if let meeting = meeting(job.id), let problem = problem(of: meeting) {
            announce("\(meeting.title), \(problem.title)", .high)
        }
    }

    private enum ImportEvent: Sendable {
        case measured(Meeting)
        case progress(Double)
    }

    private func reporting<Event: Sendable, Value: Sendable>(
        _ show: @escaping @MainActor (Event) -> Void,
        work: @Sendable (AsyncStream<Event>.Continuation) async throws -> Value
    ) async throws -> Value {
        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        let follower = Task {
            for await event in events { show(event) }
        }
        defer { continuation.finish() }
        let value = try await work(continuation)
        continuation.finish()
        await follower.value
        return value
    }
}
