import Foundation
import Testing
import os

public struct Scratch: SuiteTrait, TestTrait, TestScoping {
    @TaskLocal private static var current: ScratchRun?

    public var isRecursive: Bool { true }

    public static var folder: URL {
        if let current { return current.folder }
        Issue.record("Add the .scratch trait to this test or its suite")
        return FileManager.default.temporaryDirectory.appending(path: "bilby-unscoped-\(UUID().uuidString)")
    }

    public static func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: folder.appending(path: "defaults").path))
    }

    public static func beforeCleanup(_ work: @escaping @Sendable () async -> Void) {
        guard let current else {
            Issue.record("Add the .scratch trait to this test or its suite")
            return
        }
        current.pending.withLock { $0.append(work) }
    }

    public func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        let run = try ScratchRun(for: test)
        do {
            try await Self.$current.withValue(run) { try await function() }
        } catch {
            await run.finish()
            throw error
        }
        await run.finish()
    }

    static func remove(_ folder: URL) throws {
        guard isScratchFolder(folder) else { throw ScratchError.notAScratchFolder }
        let manager = FileManager.default
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let items = manager.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        while let item = items?.nextObject() as? URL {
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
            }
        }
        try manager.removeItem(at: folder)
    }

    static func isScratchFolder(_ folder: URL) -> Bool {
        let manager = FileManager.default
        let folder = folder.standardizedFileURL
        let type = (try? manager.attributesOfItem(atPath: folder.path))?[.type] as? FileAttributeType
        return type == .typeDirectory && folder.lastPathComponent.hasPrefix("bilby-")
            && folder.deletingLastPathComponent().resolvingSymlinksInPath().path
                == manager.temporaryDirectory.resolvingSymlinksInPath().path
    }
}

extension Trait where Self == Scratch {
    public static var scratch: Self { Self() }
}

enum ScratchError: Error {
    case notAScratchFolder
}

private final class ScratchRun: Sendable {
    let folder: URL
    let pending = OSAllocatedUnfairLock(initialState: [@Sendable () async -> Void]())

    init(for test: Test) throws {
        let name = test.name.prefix { $0.isLetter || $0.isNumber }
        folder = FileManager.default.temporaryDirectory.appending(
            path: "bilby-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    func finish() async {
        for work in pending.withLock({ $0 }) {
            await work()
        }
        try? Scratch.remove(folder)
    }
}
