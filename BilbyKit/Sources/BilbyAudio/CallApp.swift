import AppKit
import CoreAudio
import Foundation
import os

public struct CallApp: Hashable, Sendable {
    public var name: String
    public var bundleIdentifier: String?
    public var isBrowser: Bool

    public init(name: String, bundleIdentifier: String? = nil, isBrowser: Bool = false) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.isBrowser = isBrowser
    }

    static func opensWebPages(_ info: [String: Any]?) -> Bool {
        let types = info?["CFBundleURLTypes"] as? [[String: Any]] ?? []
        return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains("https") == true }
    }
}

package struct OngoingCall: Hashable, Sendable {
    package var app: CallApp?
    package var playsSound: Bool

    var isCertain: Bool {
        app != nil && playsSound
    }

    func isLikelier(than other: OngoingCall?) -> Bool {
        guard let other else { return true }
        return playsSound == other.playsSound ? app != nil && other.app == nil : playsSound
    }
}

package struct AudioProcess: Hashable, Sendable {
    package var pid: pid_t
    package var bundleIdentifier: String
    package var path: String?
    package var usesMicrophone: Bool
    package var playsSound: Bool

    private static let macOSListeners = [
        "com.apple.siri", "com.apple.assistant", "com.apple.corespeech", "com.apple.speech",
        "com.apple.inputmethod.ironwood", "com.apple.accessibility", "com.apple.controlcenter",
        "com.apple.sound-settings",
    ]

    var listensForMacOS: Bool {
        let identifier = bundleIdentifier.lowercased()
        return Self.macOSListeners.contains { identifier.hasPrefix($0) }
    }

    var appURL: URL? {
        guard let path else { return nil }
        let components = path.split(separator: "/")
        guard let last = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        let app = "/" + components[...last].joined(separator: "/")
        return app.contains("/System/Library/") ? nil : URL(filePath: app, directoryHint: .isDirectory)
    }
}

extension OngoingCall {
    private static let shortNames = ["zoom.us": "Zoom", "Google Chrome": "Chrome"]

    static func find(
        among processes: [AudioProcess], except ownProcess: pid_t, describing app: (URL) -> CallApp?
    ) -> OngoingCall? {
        let callers = processes.filter { $0.usesMicrophone && $0.pid != ownProcess && !$0.listensForMacOS }
        guard !callers.isEmpty else { return nil }
        let playing = Set(processes.filter(\.playsSound).map { $0.appURL?.path ?? "\($0.pid)" })
        let isPlaying = { (caller: AudioProcess) in playing.contains(caller.appURL?.path ?? "\(caller.pid)") }
        let heard = callers.filter(isPlaying)
        guard let url = (heard.isEmpty ? callers : heard).lazy.compactMap(\.appURL).first else {
            return OngoingCall(app: nil, playsSound: !heard.isEmpty)
        }
        var found = app(url) ?? CallApp(name: url.deletingPathExtension().lastPathComponent)
        found.name = shortNames[found.name] ?? found.name
        return OngoingCall(app: found, playsSound: !heard.isEmpty)
    }
}

package enum AudioProcesses {
    private static let logger = Logger(subsystem: "io.github.cassidy321.bilby", category: "call")
    private static let queue = DispatchQueue(label: "io.github.cassidy321.bilby.call", qos: .userInitiated)

    package static func ongoingCall() async -> OngoingCall? {
        await queue.run { readOngoingCall() }
    }

    package static func active() throws -> [AudioProcess] {
        try HALProperty.objects(kAudioHardwarePropertyProcessObjectList, of: HALProperty.system).compactMap(process)
    }

    private static func readOngoingCall() -> OngoingCall? {
        do {
            return try OngoingCall.find(among: active(), except: getpid(), describing: runningApp)
        } catch {
            logger.error("The audio processes are unknown: \(logDescription(of: error), privacy: .public)")
            return nil
        }
    }

    private static func process(_ object: AudioObjectID) -> AudioProcess? {
        let usesMicrophone = isOn(kAudioProcessPropertyIsRunningInput, object)
        let playsSound = isOn(kAudioProcessPropertyIsRunningOutput, object)
        guard usesMicrophone || playsSound,
            let pid = try? HALProperty.read(kAudioProcessPropertyPID, of: object, initial: pid_t(0))
        else { return nil }
        return AudioProcess(
            pid: pid, bundleIdentifier: (try? HALProperty.string(kAudioProcessPropertyBundleID, of: object)) ?? "",
            path: path(of: pid), usesMicrophone: usesMicrophone, playsSound: playsSound)
    }

    private static func isOn(_ selector: AudioObjectPropertySelector, _ object: AudioObjectID) -> Bool {
        (try? HALProperty.read(selector, of: object, initial: UInt32(0))) == 1
    }

    private static func path(of pid: pid_t) -> String? {
        let size = 4 * Int(MAXPATHLEN)
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: size) { buffer in
            let length = proc_pidpath(pid, buffer.baseAddress, UInt32(size))
            return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
        }
    }

    private static func runningApp(at url: URL) -> CallApp? {
        let app = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == url.path }
        guard let app, let name = app.localizedName else { return nil }
        return CallApp(
            name: name, bundleIdentifier: app.bundleIdentifier,
            isBrowser: CallApp.opensWebPages(Bundle(url: url)?.infoDictionary))
    }
}
