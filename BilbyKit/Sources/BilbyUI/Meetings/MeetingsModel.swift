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

    static let copiedFeedback = Duration.seconds(1.5)
    static let slots: [MeetingJob.Work: Int] = [
        .importing: max(4, ProcessInfo.processInfo.activeProcessorCount), .assembling: 2, .transcribing: 2,
    ]
    static let shownAtLaunchKey = "meetingShownAtLaunch"

    private(set) var isLoaded = false
    private(set) var meetings: [Meeting] = []
    private(set) var deleted: [Meeting] = []
    private(set) var today = Date.now
    private(set) var section: MeetingsSection = .meetings {
        willSet { if newValue != section { finishTyping() } }
    }
    private(set) var jobs: [UUID: MeetingJob] = [:]
    private(set) var refusedImports: [RefusedImport] = []
    private(set) var retryDates: [UUID: Date] = [:]
    private(set) var serverAnswers: [UUID: String] = [:]
    private(set) var reading: Reading?
    private(set) var copiedID: UUID?
    private(set) var renamingID: UUID?
    private(set) var listFocusRequests = 0
    private(set) var countedDurations: [UUID: TimeInterval] = [:]
    private var newerRecordings: Set<UUID> = []
    var namesNotSaved: [UUID: String] = [:]
    var isNamingVoice = false
    var isCorrecting = false
    var writtenEdits: [UUID: StoredEdits] = [:]
    var unsavedEdits: [UUID: Edits] = [:]
    var setsNamesAside: Set<UUID> = []
    @ObservationIgnored var namesConsented: Set<UUID> = []
    @ObservationIgnored var afterLosingNames: LosingNames?
    @ObservationIgnored var namesScan: Task<Void, Never>?
    @ObservationIgnored var hasScannedNames = false
    @ObservationIgnored var announcedOnReading: ChangeToAnnounce?
    @ObservationIgnored var endTyping: (() -> Void)?
    @ObservationIgnored weak var voiceNamer: VoiceNamer?
    @ObservationIgnored weak var corrector: Corrector?
    private(set) var showsRecording = false {
        willSet { if newValue != showsRecording { finishTyping() } }
    }
    var recordingAwaitsFocus = false
    private(set) var recordingInProgress: UUID? {
        didSet { notices.isDuringARecording = recordingInProgress != nil }
    }
    var selectedID: UUID? {
        willSet { if newValue != selectedID { finishTyping() } }
    }
    private var reopeningID: UUID?
    var deletedSelectionID: UUID?
    var hover: FileHover?
    var failure: String?
    @ObservationIgnored var pasteboard = NSPasteboard.general
    @ObservationIgnored weak var undoManager: UndoManager?

    let engines: EnginesModel
    let store: MeetingStore
    let notices: Notices
    @ObservationIgnored var workChanged: (() -> Void)?
    @ObservationIgnored var recordingStarts: (() -> Void)?
    private let importer: MeetingImporter
    private let transcriber: Transcriber
    private let assemble: RecordingAssembly
    let playbackMemory: PlaybackMemory
    private let defaults: UserDefaults
    let announce: Announce
    private var turns = 0
    private var loading: Task<Void, Never>?
    private var diskWork: [UUID: Task<Void, Never>] = [:]
    private var undoTargets: [UUID: UndoTarget] = [:]
    private var editTargets: [UUID: UndoTarget] = [:]
    private var dayObserver: (any NSObjectProtocol)?
    private var activity: (any NSObjectProtocol)?
    private var copyFeedback: Task<Void, Never>?
    private let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "meetings")

    init(
        engines: EnginesModel, transcriber: Transcriber, assemble: RecordingAssembly? = nil,
        notices: Notices, defaults: UserDefaults = .standard, announce: @escaping Announce
    ) {
        self.engines = engines
        self.transcriber = transcriber
        self.notices = notices
        self.defaults = defaults
        playbackMemory = PlaybackMemory(defaults: defaults)
        reopeningID = defaults.string(forKey: Self.shownAtLaunchKey).flatMap(UUID.init(uuidString:))
        self.announce = announce
        store = transcriber.store
        importer = MeetingImporter(store: transcriber.store, convert: transcriber.convert)
        self.assemble =
            assemble ?? { [store = transcriber.store] id, progress in
                try await RecordingAssembler(store: store).assemble(id, progress: progress)
            }
        engines.causeChanged = { [weak self] cause in self?.forgetFailures(after: cause) }
    }

    public convenience init(
        engines: EnginesModel, store: MeetingStore = MeetingStore(), defaults: UserDefaults = .standard
    ) {
        self.init(
            engines: engines, transcriber: Transcriber(store: store),
            notices: Notices(defaults: defaults), defaults: defaults
        ) { text, priority in
            VoiceOver.say(text, priority: priority)
        }
    }

    var hasNoMeetings: Bool { isLoaded && meetings.isEmpty && recordingInProgress == nil }

    var isBusy: Bool { !jobs.isEmpty || recordingInProgress != nil }

    var selected: Meeting? { meeting(openID) }

    var selectedDeleted: Meeting? { deletedMeeting(deletedSelectionID) }

    var shownMeeting: Meeting? { section == .recentlyDeleted ? selectedDeleted : selected }

    var openID: UUID? { showsRecording ? recordingInProgress : selectedID }

    var isRecordingInFront: Bool { showsRecording && section == .meetings }

    var showsNoMeeting: Bool {
        section == .meetings && !showsRecording && selectedID == nil && reopeningID == nil
    }

    var hasRecentlyDeleted: Bool { !deleted.isEmpty }

    func meeting(_ id: UUID?) -> Meeting? {
        meetings.first { $0.id == id }
    }

    func deletedMeeting(_ id: UUID?) -> Meeting? {
        deleted.first { $0.id == id }
    }

    func show(_ section: MeetingsSection) {
        guard section == .meetings || hasRecentlyDeleted else { return }
        self.section = section
        if section == .recentlyDeleted, selectedDeleted == nil { deletedSelectionID = deleted.first?.id }
    }

    func toggleRecentlyDeleted(focusingList: Bool) {
        show(section == .recentlyDeleted ? .meetings : .recentlyDeleted)
        if focusingList { listFocusRequests += 1 }
    }

    func open(_ id: UUID?) {
        showsRecording = id != nil && id == recordingInProgress
        if !showsRecording { selectedID = id }
    }

    func showRecording() {
        section = .meetings
        showsRecording = true
        recordingAwaitsFocus = true
    }

    func closeRecording() {
        if isRecordingInFront { listFocusRequests += 1 }
        showsRecording = false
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
            let stored = try await store.meetings()
            let missing = stored.filter { meeting($0.id) == nil && $0.id != recordingInProgress }
            meetings = (meetings + missing).sorted(by: Meeting.newestFirst)
            defaults.removeObject(forKey: Self.shownAtLaunchKey)
        } catch {
            logger.error("Meetings unreadable: \(error)")
            failure = localized("Bilby couldn’t read your meetings: \(error.localizedDescription)")
        }
        if meeting(selectedID) == nil { selectedID = meeting(reopeningID)?.id }
        reopeningID = nil
        do {
            try await store.recentlyDeleted().forEach(insertDeleted)
        } catch {
            logger.error("Recently deleted meetings unreadable: \(error)")
        }
        isLoaded = true
        eraseExpired()
        followDays()
        await scanNames()
        await recoverRecordings()
    }

    private func recoverRecordings() async {
        for meeting in await store.unfinishedRecordings(among: meetings)
        where jobs[meeting.id] == nil && self.meeting(meeting.id) != nil {
            if meeting.needsAssembly { assembleLater(meeting.id) } else { eraseSegments(of: meeting.id) }
        }
        startWaitingJobs()
    }

    private func assembleLater(_ id: UUID, engineID: UUID? = nil) {
        jobs[id] = MeetingJob(id: id, turn: nextTurn(), engineID: engineID, needsAssembly: true)
    }

    private func eraseSegments(of id: UUID) {
        onDisk(id) { [assemble] in
            do {
                _ = try await assemble(id) { _ in }
            } catch {
                self.logger.error("Recorded segments left behind: \(error)")
            }
        }
    }

    func startsRecording(_ id: UUID) {
        recordingStarts?()
        recordingInProgress = id
        stayAwakeWhileBusy()
    }

    func recordingDidNotStart() {
        recordingInProgress = nil
        startWaitingJobs()
    }

    func finish(_ meeting: Meeting, with engineID: UUID?) {
        defer {
            if recordingInProgress == meeting.id { recordingInProgress = nil }
            startWaitingJobs()
        }
        guard countedDurations[meeting.id] == nil, deletedMeeting(meeting.id) == nil,
            self.meeting(meeting.id)?.needsAssembly != false
        else { return }
        countedDurations[meeting.id] = meeting.duration
        var recorded = meeting
        recorded.duration = 0
        insert(recorded)
        if selectedID == nil { selectedID = meeting.id }
        if let job = jobs[meeting.id] {
            job.engineID = job.engineID ?? engineID
        } else {
            assembleLater(meeting.id, engineID: engineID)
        }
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
        open(first.meeting.id)
        section = .meetings
        announce(
            drafts.count == 1
                ? localized("Importing \(first.meeting.title)") : localized("Importing \(drafts.count) files"), .medium)
        startWaitingJobs()
        return drafts.map(\.meeting.id)
    }

    func transcribe(_ ids: [UUID], with engine: Engine?) {
        finishTyping()
        for id in ids {
            if let job = jobs[id] {
                job.engineID = job.engineID ?? engine?.id
            } else if let meeting = meeting(id), canTranscribe(meeting), engine != nil || meeting.awaitsAssembly,
                mayTranscribe(id, with: engine)
            {
                jobs[id] = MeetingJob(
                    id: id, turn: nextTurn(), engineID: engine?.id, needsAssembly: meeting.needsAssembly)
                namesConsented.remove(id)
                forgetCause(of: id)
            }
        }
        startWaitingJobs()
    }

    func perform(_ action: StatusCard.Action, on id: UUID, navigation: AppNavigation) {
        switch action {
        case .cancel, .cancelImport: cancel(id)
        case .retry where meeting(id).map(failedWithoutSending) == true: transcribe([id], with: nil)
        case .transcribe, .retry:
            let engine = engines.defaultEngine
            transcribeAgain(id, with: engine, navigation: navigation) { self.transcribe([id], with: engine) }
        case .retranscribe: retranscribe(id, navigation: navigation)
        case .addEngine:
            transcribeAgain(id, with: nil, navigation: navigation) { navigation.addEngine(toTranscribe: [id]) }
        case .changeKey:
            if let engine = failedEngine(of: id) { navigation.repairKey(of: engine.id) }
        case .editEngine:
            guard let meeting = meeting(id), let engine = failedEngine(of: id) else { return }
            engines.selectedID = engine.id
            let reason = [problem(of: meeting)?.title, card(for: meeting, now: .now)?.quote].compactMap { $0 }
            navigation.edit(engine.id, reason: reason.joined(separator: "\n"))
        case .limitAndRetry(let limit):
            transcribeAgain(id, with: failedEngine(of: id), navigation: navigation) {
                self.limitUploads(of: id, to: limit)
            }
        case .showInFinder: showInFinder(id)
        }
    }

    func failedWithoutSending(_ meeting: Meeting) -> Bool {
        meeting.needsAssembly && meeting.transcription.engineID == nil
    }

    func failedEngine(of id: UUID) -> Engine? {
        meeting(id).flatMap { engines.engine($0.transcription.engineID) }
    }

    func cause(of meeting: Meeting) -> FailureCause? {
        let status = meeting.transcription
        guard status.state == .failed, let engine = engines.engine(status.engineID) else { return nil }
        return switch status.error {
        case .unauthorized: .key(account: engine.accountID)
        case .rejected, .unreadable, .tooLarge: .settings(engine: engine.id)
        default: nil
        }
    }

    func waitingForKey(of engine: Engine) -> [Meeting] {
        meetings.filter { meeting in
            jobs[meeting.id] == nil && cause(of: meeting) == .key(account: engine.accountID)
                && mayTranscribe(meeting.id, with: engines.engine(meeting.transcription.engineID), whenUnread: false)
        }
    }

    func saveKey(_ key: String, andRetryWith engine: Engine) {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, engines.account(for: engine) != nil
        else { return }
        let waiting = waitingForKey(of: engine)
        for meeting in waiting.filter({ $0.id == selectedID }) + waiting.filter({ $0.id != selectedID }) {
            if let used = engines.engine(meeting.transcription.engineID) { transcribe([meeting.id], with: used) }
        }
        engines.changeKey(key, of: engine)
        announceRestart(of: waiting.count)
    }

    func limitUploads(of id: UUID, to limit: Int) {
        guard var engine = failedEngine(of: id), !engines.settings.isReadOnly else { return }
        engine.uploadLimit = limit
        transcribe([id], with: engine)
        engines.update(engine)
        announceRestart(of: 1)
    }

    private func announceRestart(of count: Int) {
        guard count > 0 else { return }
        announce(
            count == 1
                ? localized("Transcription started again") : localized("\(count) transcriptions started again"),
            .medium)
    }

    func forgetFailures(after cause: FailureCause) {
        for meeting in meetings where jobs[meeting.id] == nil && self.cause(of: meeting) == cause {
            forgetFailure(of: meeting.id)
        }
    }

    private func forgetFailure(of id: UUID) {
        forgetCause(of: id)
        setStatus(TranscriptionStatus(state: .none), of: id)
        onDisk(id) { [store] in
            _ = try? await store.update(id) { stored in
                guard stored.transcription.state == .failed else { return }
                stored.transcription = stored.transcription.replaced(by: TranscriptionStatus(state: .none))
            }
        }
    }

    private func forgetCause(of id: UUID) {
        retryDates[id] = nil
        serverAnswers[id] = nil
    }

    private func causeChanged(since endpoint: Endpoint, failure: TranscriptionFailure) -> Bool {
        guard let engine = engines.engine(endpoint.engine.id) else { return false }
        let used = endpoint.engine
        return switch failure {
        case .unauthorized: engines.keyEndings[engine.accountID] != endpoint.key.map(MaskedKey.ending)
        case .rejected, .unreadable, .tooLarge:
            engine.model != used.model || engine.parameters != used.parameters || engine.uploadLimit != used.uploadLimit
        default: false
        }
    }

    func reveal(_ id: UUID) {
        if id == recordingInProgress { return showRecording() }
        guard meeting(id) != nil || !isLoaded else { return }
        show(.meetings)
        open(id)
        listFocusRequests += 1
    }

    func showAtNextLaunch(_ id: UUID) {
        defaults.set(id.uuidString, forKey: Self.shownAtLaunchKey)
    }

    func stopAll() {
        for job in jobs.values {
            job.task?.cancel()
        }
        jobs.removeAll()
        stayAwakeWhileBusy()
    }

    func retranscribe(_ id: UUID, navigation: AppNavigation) {
        guard let meeting = meeting(id), canRetranscribe(meeting) else { return }
        guard let engine = engines.defaultEngine else {
            if engines.isLoaded, engines.settings.engines.isEmpty, !engines.settings.isReadOnly {
                transcribeAgain(id, with: nil, navigation: navigation) { navigation.addEngine(toTranscribe: [id]) }
            }
            return
        }
        transcribeAgain(id, with: engine, navigation: navigation) { self.transcribe([id], with: engine) }
    }

    func importFiles(_ files: [URL], navigation: AppNavigation) {
        let ids = importFiles(files)
        guard !ids.isEmpty, engines.isLoaded, engines.settings.engines.isEmpty, !engines.settings.isReadOnly else {
            return
        }
        navigation.addEngine(toTranscribe: ids)
    }

    func canTranscribe(_ meeting: Meeting) -> Bool {
        jobs[meeting.id] == nil && !isFromNewerBilby(meeting)
            && reading(of: meeting.id) != .newer && !blocksTranscribing(meeting.id)
    }

    func isFromNewerBilby(_ meeting: Meeting) -> Bool {
        meeting.isReadOnly || newerRecordings.contains(meeting.id)
    }

    func canRetranscribe(_ meeting: Meeting) -> Bool {
        canTranscribe(meeting) && hasTranscript(meeting)
    }

    func cancel(_ id: UUID) {
        guard let job = jobs[id], let meeting = meeting(id), !job.isOnlyAssembling, !job.isSaving else { return }
        if job.work == .transcribing, !transcriber.cancel(id) {
            job.isSaving = true
            return
        }
        if job.work == .assembling { job.engineID = nil } else { stop(job) }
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
            if job.work == .transcribing {
                guard transcriber.cancel(job.id) else {
                    job.isSaving = true
                    continue
                }
                stop(job)
            } else {
                job.engineID = nil
            }
        }
        engines.remove(engine)
        startWaitingJobs()
    }

    func canRename(_ meeting: Meeting) -> Bool {
        !meeting.isReadOnly && !meeting.isDeleted
    }

    func startRenaming(_ id: UUID) {
        finishTyping()
        guard let meeting = meeting(id), canRename(meeting) else { return }
        open(id)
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

    func saveTitle(_ title: String, of id: UUID, revertingTo previous: String) {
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
        finishTyping()
        if renamingID == id { renamingID = nil }
        let job = jobs[id]
        let source = job?.isImporting == true ? job?.source : nil
        let cancels = job.map { $0.work != .transcribing || (!$0.isSaving && transcriber.cancel(id)) } ?? false
        if let job { stop(job) }
        guard let meeting = meeting(id) else { return }
        remove(id)
        forgetCause(of: id)
        transcriber.forgetAnswers(for: id)
        if copiedID == id { copiedID = nil }
        if reading?.key.id == id { reading = nil }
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
            job?.engineID == nil || !cancels
                ? localized("\(meeting.title) moved to Recently Deleted")
                : localized("\(meeting.title) moved to Recently Deleted. Transcription cancelled."), .high)
        onDisk(id) { [store] in
            if let error = await self.writeNames(of: id) { return self.notTrashed(meeting, error) }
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
        if meeting.awaitsAssembly { assembleLater(meeting.id) }
        startWaitingJobs()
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
        open(meeting.id)
        if announces { announce(localized("\(meeting.title) recovered"), .high) }
        registerUndo(undoName, for: meeting.id) { $0.moveToTrash(meeting.id, at: .now, undoName: undoName) }
        if source == nil {
            restoreFolder(of: restored, trashed: trashed)
            if restored.awaitsAssembly { assembleLater(meeting.id) }
        }
        startWaitingJobs()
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
        playbackMemory.forget(erased.map(\.id))
        for meeting in erased {
            removeDeleted(meeting.id)
            forgetUndo(of: meeting.id)
            if reading?.key.id == meeting.id { reading = nil }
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

    func registerUndo(
        _ name: String, for id: UUID, ofEdits: Bool = false, _ action: @escaping @MainActor (MeetingsModel) -> Void
    ) {
        guard let undoManager else { return }
        let target = (ofEdits ? editTargets[id] : undoTargets[id]) ?? UndoTarget()
        if ofEdits { editTargets[id] = target } else { undoTargets[id] = target }
        undoManager.registerUndo(withTarget: target) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
        undoManager.setActionName(name)
    }

    private func forgetUndo(of id: UUID) {
        forgetEditsUndo(of: id)
        guard let target = undoTargets.removeValue(forKey: id) else { return }
        undoManager?.removeAllActions(withTarget: target)
    }

    private func forgetEditsUndo(of id: UUID) {
        guard let target = editTargets.removeValue(forKey: id) else { return }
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
        transcriber.forgetAnswers(for: job.id)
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
    func onDisk(_ id: UUID, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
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
            if selectedID == nil, recordingInProgress != nil { showsRecording = true }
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

    func setVoiceCount(_ count: Int, of id: UUID) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        meetings[index].transcription.result?.voices = count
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
        var free = Self.slots
        for job in byTurn where job.task != nil { free[job.work, default: 0] -= 1 }
        for job in byTurn where job.task == nil && free[job.work, default: 0] > 0 {
            let previous = diskWork[job.id]
            switch job.work {
            case .importing:
                guard let source = job.source else { continue }
                job.task = Task(priority: .utility) {
                    await previous?.value
                    await runImport(job, of: source)
                }
            case .assembling:
                job.task = Task(priority: .utility) {
                    await previous?.value
                    await runAssembly(job)
                }
            case .transcribing:
                guard let engineID = job.engineID else { continue }
                job.step = leavesInTwoTracks(job.id, with: engineID) ? .preparingCall(0) : .preparing(0)
                job.task = Task {
                    await previous?.value
                    await runTranscription(job, with: engineID)
                }
            }
            free[job.work, default: 0] -= 1
        }
        if jobs.values.contains(where: { $0.work == .transcribing && $0.task != nil }) {
            notices.askForTranscriptions()
        }
        stayAwakeWhileBusy()
        workChanged?()
    }

    func leavesInTwoTracks(_ id: UUID, with engineID: UUID) -> Bool {
        guard meeting(id)?.origin.kind == .recorded, let engine = engines.engine(engineID) else { return false }
        return !engines.lacksTimes(engine) && !transcriber.hasAnswers(for: id)
    }

    private func stayAwakeWhileBusy() {
        if !isBusy {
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
            waitForEngine(job)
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

    private func waitForEngine(_ job: MeetingJob) {
        job.audioIsReady()
        if job.engineID == nil { jobs.removeValue(forKey: job.id) }
    }

    private func runAssembly(_ job: MeetingJob) async {
        await load()
        guard isCurrent(job) else { return }
        let id = job.id
        do {
            let assembled = try await reporting { (done: Double) in
                if self.isCurrent(job) { job.step = .assembling(done) }
            } work: { [assemble] events in
                try await assemble(id) { events.yield($0) }
            }
            guard isCurrent(job) else { return }
            replace(assembled)
            countedDurations[id] = nil
            waitForEngine(job)
        } catch {
            guard isCurrent(job) else { return }
            jobs.removeValue(forKey: id)
            notAssembled(job, error)
        }
        startWaitingJobs()
    }

    private func notAssembled(_ job: MeetingJob, _ error: any Error) {
        logger.error("Recording not assembled: \(error)")
        switch error {
        case is CancellationError, RecordingAssemblyError.inUse: return
        case MeetingStoreError.newerFormat: newerRecordings.insert(job.id)
        case AudioTranscoderError.noAudioTrack:
            let status = TranscriptionStatus(state: .failed, error: .noSpeech)
            setStatus(status, of: job.id)
            onDisk(job.id) { [store] in
                _ = try? await store.update(job.id) { $0.transcription = status }
            }
        case AudioTranscoderError.unreadable, MeetingStoreError.notFound:
            setStatus(TranscriptionStatus(state: .failed, error: .audioUnreadable, engineID: job.engineID), of: job.id)
        default: setStatus(TranscriptionStatus(state: .failed, error: .local, engineID: job.engineID), of: job.id)
        }
        if job.engineID != nil { tellProblem(of: job.id) }
    }

    private func runTranscription(_ job: MeetingJob, with engineID: UUID) async {
        guard !Task.isCancelled, let meeting = meeting(job.id) else { return }
        var endpoint: Endpoint?
        do {
            let target = try await engines.endpoint(for: engineID)
            endpoint = target
            let lacksTimes = engines.lacksTimes(target.engine)
            let done = try await reporting { (phase: TranscriptionPhase) in
                self.show(phase, of: job, endpoint: target)
            } work: { [transcriber] phases in
                try await transcriber.transcribe(meeting, with: target, lacksTimes: lacksTimes) { phases.yield($0) }
            }
            replace(done)
            forgetUnsavedNames(of: job.id)
            if isCurrent(job) { forgetEditsUndo(of: job.id) }
            if isCurrent(job), let meeting = self.meeting(job.id) {
                announce(localized("\(meeting.title): transcript ready"), .medium)
                tell(meeting, localized("Transcript ready · \(Wording.audioLength(meeting.duration)) of audio"))
            }
        } catch {
            fail(job, with: error, endpoint: endpoint)
        }
        if isCurrent(job) { jobs.removeValue(forKey: job.id) }
        startWaitingJobs()
    }

    private func show(_ phase: TranscriptionPhase, of job: MeetingJob, endpoint: Endpoint) {
        if case .answered(let timing, let speakers) = phase {
            let separates = speakers || engines.separatesVoices(endpoint.engine)
            return engines.learn(.answered(timing: timing, speakers: separates), from: endpoint)
        }
        guard isCurrent(job), let title = meeting(job.id)?.title else { return }
        let uploading = localized("\(title): uploading to \(endpoint.engine.name)")
        switch phase {
        case .answered: break
        case .saving: job.isSaving = true
        case .preparing(let done):
            job.step = .preparing(done)
        case .uploading(let sent, let chunk, let plan):
            if chunk == 1, case .preparing = job.step {
                announce(uploading, .medium)
            }
            job.step = .uploading(sent: sent, chunk: chunk, plan: plan)
        case .transcribing(let chunk, let plan):
            if chunk == 1 { announce(localized("\(title): transcription in progress"), .medium) }
            job.step = .transcribing(since: .now, chunk: chunk, plan: plan)
        case .preparingCall(let done):
            job.step = .preparingCall(done)
        case .uploadingCall(let tracks):
            switch job.step {
            case .preparing, .preparingCall: announce(uploading, .medium)
            default: break
            }
            job.step = .uploadingCall(tracks)
        case .transcribingCall(let tracks):
            if !job.isTranscriptionAnnounced {
                job.isTranscriptionAnnounced = true
                announce(localized("\(title): transcription in progress"), .medium)
            }
            job.step = .transcribingCall(since: .now, tracks)
        }
    }

    private func fail(_ job: MeetingJob, with error: any Error, endpoint: Endpoint?) {
        guard isCurrent(job) else { return }
        if error is CancellationError || error is EngineRegistryError {
            setStatus(TranscriptionStatus(state: .none), of: job.id)
            return
        }
        let failure = TranscriptionFailure(error)
        logger.error("Transcription failed: \(failure.rawValue, privacy: .public)")
        if let endpoint, causeChanged(since: endpoint, failure: failure) {
            forgetFailure(of: job.id)
            return
        }
        setStatus(.failed(error, engineID: job.engineID), of: job.id)
        if let endpoint, let error = error as? EngineError {
            retryDates[job.id] = error.retryAfter.map(Date.now.addingTimeInterval)
            if error.failure == .rejected, error.status != nil, let message = error.message {
                serverAnswers[job.id] = ServerAnswer.shown(message, hiding: endpoint.key)
            }
            if error.failure == .unauthorized {
                engines.learn(.failed(.unauthorized, status: error.status), from: endpoint)
            }
        }
        tellProblem(of: job.id)
    }

    private func tellProblem(of id: UUID) {
        guard let meeting = meeting(id), let problem = problem(of: meeting) else { return }
        announce("\(meeting.title), \(problem.title)", .high)
        tell(meeting, problem.stopped)
    }

    private func tell(_ meeting: Meeting, _ text: String) {
        notices.tell(Notice(subject: .transcription, meetingID: meeting.id, title: meeting.title, body: text))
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
