import BilbyAudio
import BilbyTestSupport
import Foundation
import Testing

@testable import BilbyUI

@MainActor
@Suite(.timeLimit(.minutes(5)), .scratch)
struct RecordingPermissionsTests {
    @Test func theWaitForTheAnswerIsShown() async throws {
        let fake = FakeAccess(.notAsked)
        fake.hold()
        let permissions = RecordingPermissions(access: fake.access, defaults: try Scratch.defaults())
        await permissions.refresh()

        let asking = Task { await permissions.askForTheMicrophone() }
        try await wait { permissions.waitingFor == .microphone }
        await permissions.askForTheMicrophone()
        await permissions.askForTheCallAudio()
        fake.release()
        await asking.value

        #expect(permissions.waitingFor == nil)
        #expect(permissions.microphone == .granted)
        #expect(fake.questions == ["microphone"])
    }

    @Test func theCallAudioAsksForTheMicrophoneFirst() async throws {
        let fake = FakeAccess(.notAsked)
        let permissions = RecordingPermissions(access: fake.access, defaults: try Scratch.defaults())
        await permissions.refresh()

        await permissions.askForTheCallAudio()

        #expect(fake.questions == ["microphone", "call audio"])
        #expect(permissions.microphone == .granted)
        #expect(permissions.hasAskedForCallAudio)
    }

    @Test func theCallAudioStaysAskedAtTheNextLaunch() async throws {
        let fake = FakeAccess(.granted)
        let defaults = try Scratch.defaults()
        let first = RecordingPermissions(access: fake.access, defaults: defaults)
        #expect(!first.hasAskedForCallAudio)
        await first.askForTheCallAudio()

        #expect(RecordingPermissions(access: fake.access, defaults: defaults).hasAskedForCallAudio)
    }

    @Test func aChangeMadeInTheSettingsIsReadAgain() async throws {
        let fake = FakeAccess(.notAsked)
        fake.willAnswer(.denied)
        let permissions = RecordingPermissions(access: fake.access, defaults: try Scratch.defaults())
        await permissions.askForTheMicrophone()
        #expect(permissions.microphone == .denied)

        fake.set(.granted)
        await permissions.refresh()
        #expect(permissions.microphone == .granted)
    }
}
