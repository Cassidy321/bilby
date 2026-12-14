import BilbyCore
import BilbyEngines
import Foundation
import Testing

@testable import BilbyUI

@MainActor
struct RepairTests {
    private let account = Account(
        name: "Mistral", baseURL: URL(string: "https://api.mistral.ai/v1") ?? URL(filePath: "/"))
    private let home = Account(name: "Home", baseURL: URL(string: "http://192.168.1.40/v1") ?? URL(filePath: "/"))

    private func problem(
        _ failure: TranscriptionFailure, status: Int? = nil, limit: Int? = nil, account: Account? = nil
    ) -> TranscriptionProblem {
        let account = account ?? self.account
        let engine = Engine(name: "Voxtral mini", accountID: account.id, model: "voxtral", uploadLimit: limit)
        return TranscriptionProblem(
            failure, status: status, engine: engine, account: account, uploadSize: 31_200_000, retryDate: nil)
    }

    @Test func eachFailureOffersTheGestureThatRepairsIt() {
        #expect(problem(.unauthorized, status: 401).fix == .changeKey)
        #expect(problem(.rejected, status: 400).fix == .editEngine)
        #expect(problem(.rejected).fix == nil)
        #expect(problem(.unreadable).fix == .editEngine)
        #expect(problem(.tooLarge, status: 413).fix == .limitAndRetry(25_000_000))
        #expect(problem(.tooLarge, status: 413, limit: 50_000_000).fix == .limitAndRetry(25_000_000))
        #expect(problem(.tooLarge, status: 413, limit: 25_000_000).fix == .limitAndRetry(12_000_000))
        #expect(problem(.tooLarge, status: 413, limit: 1_500_000).fix == .editEngine)
        #expect(problem(.audioUnreadable).fix == .showInFinder)
        for failure in [TranscriptionFailure.offline, .timedOut, .server, .rateLimited, .local, .alreadyRunning] {
            #expect(problem(failure).fix == nil)
            #expect(problem(failure).canRetry)
        }
    }

    @Test func tryingAgainIsOfferedOnlyWhenItCanWork() {
        #expect(!problem(.tooLarge, status: 413).canRetry)
        #expect(problem(.unauthorized, status: 401).canRetry)
        #expect(!problem(.audioUnreadable).keepsAudio)
    }

    @Test func theNoticeNamesTheCause() {
        #expect(
            problem(.unauthorized, status: 401).stopped
                == localized("Transcription stopped: key refused by \("api.mistral.ai")"))
        let label = localized("Server not responding")
        #expect(
            problem(.offline, account: home).stopped
                == localized("Transcription stopped: \(Wording.uncapitalized(label))"))
    }

    @Test func theServerAnswerNeverShowsTheKey() {
        let key = "sk-live-9f8e7d6c5b4a3210"
        let mask = MaskedKey(ending: "3210").shown
        #expect(ServerAnswer.shown("Bad key \(key) for model", hiding: key) == "Bad key \(mask) for model")
        #expect(ServerAnswer.shown("Key sk-live-9f8e7d6c… is wrong", hiding: key) == "Key \(mask)… is wrong")
        #expect(ServerAnswer.shown("model\n   voxtral  unknown", hiding: nil) == "model voxtral unknown")
        let parameter = "Unknown parameter timestamp_granularities"
        #expect(ServerAnswer.shown(parameter, hiding: key) == parameter)
        #expect(ServerAnswer.shown("   ", hiding: key) == nil)
        let long = String(repeating: "word ", count: 100)
        #expect(ServerAnswer.shown(long, hiding: nil)?.count == ServerAnswer.longest)
    }

    @Test func onlyARefusedKeyShowsChangeKeyInTheSettings() {
        let refused = EngineStatus.failure(
            EngineTestResult(host: "h", outcome: .failed(.unauthorized, status: 401)))
        let down = EngineStatus.failure(EngineTestResult(host: "h", outcome: .failed(.server, status: 503)))
        #expect(refused.isKeyRefused)
        #expect(!down.isKeyRefused)
        #expect(!EngineStatus.untested.isKeyRefused)
    }

    @Test func repairsOpenOnlyOverAFreeWindow() {
        let navigation = AppNavigation()
        let engine = UUID()
        navigation.openSettings()
        navigation.repairKey(of: engine)
        navigation.edit(engine)
        #expect(navigation.dialog == nil)
        #expect(navigation.editedEngine == nil)

        navigation.closeSettings()
        navigation.repairKey(of: engine)
        #expect(navigation.dialog == .repairKey(engine))
        #expect(navigation.settings == nil)
    }
}
