import Foundation
import Testing

@testable import BilbyAudio

struct CallAppTests {
    private static let ownProcess: pid_t = 1
    private static let zoom = "/Applications/zoom.us.app/Contents/MacOS/zoom.us"
    private static let chromeHelper = """
        /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/143.0.7499.41/\
        Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper
        """
    private static let faceTimeService = "/usr/libexec/avconferenced"
    private static let safariService = """
        /System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/\
        com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU
        """

    private func process(
        _ pid: pid_t, _ bundleIdentifier: String = "", at path: String?, microphone: Bool = true, sound: Bool = false
    ) -> AudioProcess {
        AudioProcess(
            pid: pid, bundleIdentifier: bundleIdentifier, path: path, usesMicrophone: microphone, playsSound: sound)
    }

    private func call(_ processes: AudioProcess..., running: [String: CallApp] = [:]) -> OngoingCall? {
        OngoingCall.find(among: processes, except: Self.ownProcess) { running[$0.path] }
    }

    private func app(_ name: String, _ identifier: String? = nil, sound: Bool = false) -> OngoingCall {
        OngoingCall(app: CallApp(name: name, bundleIdentifier: identifier), playsSound: sound)
    }

    private func unnamed(sound: Bool = false) -> OngoingCall {
        OngoingCall(app: nil, playsSound: sound)
    }

    @Test func theAppHoldingTheMicrophoneNamesTheCall() {
        let found = call(
            process(
                2, "com.spotify.client", at: "/Applications/Spotify.app/Contents/MacOS/Spotify", microphone: false,
                sound: true),
            process(3, "us.zoom.xos", at: Self.zoom),
            running: ["/Applications/zoom.us.app": CallApp(name: "zoom.us", bundleIdentifier: "us.zoom.xos")])

        #expect(found == app("Zoom", "us.zoom.xos"))
    }

    @Test func anAppThatOpensWebPagesIsABrowser() {
        let info = { (schemes: [String]) in ["CFBundleURLTypes": [["CFBundleURLSchemes": schemes]]] as [String: Any] }

        #expect(CallApp.opensWebPages(info(["http", "https"])))
        #expect(!CallApp.opensWebPages(info(["zoommtg", "tel"])))
        #expect(!CallApp.opensWebPages(nil))
    }

    @Test func bilbyNeverNamesItself() {
        let bilby = process(
            Self.ownProcess, "io.github.cassidy321.bilby", at: "/Applications/Bilby.app/Contents/MacOS/Bilby",
            sound: true)

        #expect(call(bilby) == nil)
        #expect(call() == nil)
    }

    @Test func aHelperIsNamedAfterItsApp() {
        let chrome = CallApp(name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
        let helper = process(2, "com.google.Chrome.helper", at: Self.chromeHelper)

        #expect(
            call(helper, running: ["/Applications/Google Chrome.app": chrome])
                == app("Chrome", "com.google.Chrome"))
        #expect(call(helper) == app("Chrome"))
    }

    @Test func aHelperWithTheIdentifierOfAnotherAppIsNamedAfterItsOwn() {
        let helper = process(
            2, "company.thebrowser.browser.helper",
            at: "/Applications/Dia.app/Contents/Frameworks/Helpers/Browser Helper.app/Contents/MacOS/Browser Helper")

        #expect(call(helper) == app("Dia"))
    }

    @Test(arguments: [("com.apple.avconferenced", faceTimeService), ("com.apple.WebKit.GPU", safariService)])
    func aSystemServiceNamesNothing(bundleIdentifier: String, path: String) {
        #expect(call(process(2, bundleIdentifier, at: path, sound: true)) == unnamed(sound: true))
    }

    @Test func aProcessWithoutAPathIsStillACall() {
        #expect(call(process(2, at: nil)) == unnamed())
    }

    @Test(arguments: [
        ("com.apple.CoreSpeech", "/System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd"),
        ("com.apple.assistantd", "/System/Library/PrivateFrameworks/AssistantServices.framework/assistantd"),
        ("com.apple.Siri", "/System/Library/CoreServices/Siri.app/Contents/MacOS/Siri"),
        ("com.apple.inputmethod.ironwood", "/System/Library/Input Methods/DictationIM.app/Contents/MacOS/DictationIM"),
        (
            "com.apple.speech.localspeechrecognition",
            "/System/Library/Frameworks/Speech.framework/localspeechrecognition"
        ),
    ])
    func siriAndDictationAreNotACall(bundleIdentifier: String, path: String) {
        #expect(call(process(2, bundleIdentifier, at: path, sound: true)) == nil)
        #expect(
            call(process(2, bundleIdentifier, at: path, sound: true), process(3, at: Self.zoom))
                == app("Zoom"))
    }

    @Test func ofSeveralAppsTheOneThatAlsoPlaysSoundIsTheCall() {
        let notes = process(2, at: "/Applications/Notes Taker.app/Contents/MacOS/Notes Taker")

        #expect(call(notes, process(3, at: Self.zoom, sound: true)) == app("Zoom", sound: true))
        #expect(call(notes, process(3, at: Self.faceTimeService, sound: true)) == unnamed(sound: true))
        #expect(call(process(3, at: Self.faceTimeService), notes) == app("Notes Taker"))
    }

    @Test func theSoundMayComeFromAnotherProcessOfTheSameApp() {
        let notes = process(2, at: "/Applications/Notes Taker.app/Contents/MacOS/Notes Taker")
        let helper = process(3, at: Self.chromeHelper)
        let player = process(4, at: Self.chromeHelper, microphone: false, sound: true)

        #expect(call(notes, helper, player) == app("Chrome", sound: true))
    }

    @Test func theAudioProcessesOfThisMacCanBeRead() throws {
        for process in try AudioProcesses.active() {
            #expect(process.pid > 0)
            #expect(process.usesMicrophone || process.playsSound)
        }
    }
}
