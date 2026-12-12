import BilbyCore
import Foundation
import os

public enum EngineSettingsError: Error, Equatable {
    case newerFormat
}

public actor EngineSettingsStore {
    public static let defaultFile = URL.applicationSupportDirectory.appending(path: "Bilby/engines.json")

    public let file: URL
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Bilby", category: "engines")

    public init(file: URL = EngineSettingsStore.defaultFile) {
        self.file = file
    }

    public func load() throws -> EngineSettings {
        try loadSaved() ?? EngineSettings()
    }

    func loadSaved() throws -> EngineSettings? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        do {
            return try BilbyJSON.decoder().decode(EngineSettings.self, from: data)
        } catch {
            let aside = file.deletingLastPathComponent().appending(
                path: "engines.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: file, to: aside)
            logger.error("Unreadable engine settings moved to \(aside.lastPathComponent, privacy: .public): \(error)")
            return nil
        }
    }

    public func save(_ settings: EngineSettings) throws {
        guard !settings.isReadOnly else { throw EngineSettingsError.newerFormat }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try BilbyJSON.encoder().encode(settings).write(to: file, options: .atomic)
    }
}
