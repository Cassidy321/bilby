import Foundation
import Testing
import os

@testable import BilbyTestSupport

struct ScratchTests {
    private let manager = FileManager.default

    private func scope(_ body: @escaping @Sendable (URL) throws -> Void) async throws -> URL {
        let seen = OSAllocatedUnfairLock<URL?>(initialState: nil)
        do {
            try await Scratch().provideScope(for: try #require(Test.current), testCase: Test.Case.current) {
                seen.withLock { $0 = Scratch.folder }
                try body(Scratch.folder)
            }
        } catch is CancellationError {}
        return try #require(seen.withLock { $0 })
    }

    @Test func eachTestGetsItsOwnFolderInTheTemporaryDirectory() async throws {
        let first = try await scope { folder in #expect(Scratch.isScratchFolder(folder)) }
        let second = try await scope { _ in }

        #expect(first != second)
        #expect(
            first.deletingLastPathComponent().resolvingSymlinksInPath().path
                == manager.temporaryDirectory.resolvingSymlinksInPath().path)
    }

    @Test func removesItsOwnFolderEvenWhenItIsReadOnly() async throws {
        let folder = try await scope { folder in
            let locked = folder.appending(path: "locked/inner")
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try Data("audio".utf8).write(to: locked.appending(path: "take.wav"))
            for item in [locked, locked.deletingLastPathComponent(), folder] {
                try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: item.path)
            }
        }

        #expect(!manager.fileExists(atPath: folder.path))
    }

    @Test func removesItsFolderWhenTheTestFailsOrIsCancelled() async throws {
        let folder = try await scope { folder in
            try Data("partial".utf8).write(to: folder.appending(path: "upload.m4a"))
            throw CancellationError()
        }

        #expect(!manager.fileExists(atPath: folder.path))
    }

    @Test func waitsForLateWritesBeforeRemoving() async throws {
        let late = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        let folder = try await scope { folder in
            let save = Task {
                try? await Task.sleep(for: .milliseconds(100))
                try? FileManager.default.createDirectory(
                    at: folder.appending(path: "engines"), withIntermediateDirectories: true)
            }
            late.withLock { $0 = save }
            Scratch.beforeCleanup { await save.value }
        }
        await late.withLock { $0 }?.value

        #expect(!manager.fileExists(atPath: folder.path))
    }

    @Test func storesSettingsInsideItsFolder() async throws {
        let folder = try await scope { folder in
            let defaults = try Scratch.defaults()
            defaults.set("Voxtral", forKey: "engine")
            #expect(try Scratch.defaults().string(forKey: "engine") == "Voxtral")
        }

        #expect(!manager.fileExists(atPath: folder.path))
    }

    @Test func leavesANeighbouringFolderAlone() async throws {
        let neighbour = manager.temporaryDirectory.appending(path: "bilby-audio-neighbour-\(UUID().uuidString)")
        try manager.createDirectory(at: neighbour, withIntermediateDirectories: false)
        defer { try? Scratch.remove(neighbour) }
        let take = neighbour.appending(path: "take.wav")
        try Data("someone else's".utf8).write(to: take)

        let folder = try await scope { folder in
            try Data("mine".utf8).write(to: folder.appending(path: "take.wav"))
        }

        #expect(!manager.fileExists(atPath: folder.path))
        #expect(try Data(contentsOf: take) == Data("someone else's".utf8))
    }

    @Test func refusesAnythingButAFolderOfItsOwnInTheTemporaryDirectory() async throws {
        let outside = [
            manager.homeDirectoryForCurrentUser,
            manager.homeDirectoryForCurrentUser.appending(path: "Library/Application Support"),
            manager.homeDirectoryForCurrentUser.appending(path: "Library/Preferences"),
            URL(filePath: "/"),
            manager.temporaryDirectory,
            manager.temporaryDirectory.appending(path: "../bilby-\(UUID().uuidString)"),
        ]
        for url in outside {
            #expect(!Scratch.isScratchFolder(url), "\(url.path)")
        }
        _ = try await scope { folder in
            let nested = folder.appending(path: "bilby-nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            #expect(!Scratch.isScratchFolder(nested))
            #expect(throws: ScratchError.notAScratchFolder) { try Scratch.remove(nested) }
            #expect(FileManager.default.fileExists(atPath: nested.path))
        }
        #expect(throws: ScratchError.notAScratchFolder) {
            try Scratch.remove(URL(filePath: "/bilby-\(UUID().uuidString)"))
        }
    }
}
