import Darwin
import Foundation

public enum DurableFile {
    public static func replace(_ url: URL, with data: Data) throws {
        let folder = url.deletingLastPathComponent()
        let partial = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).partial")
        do {
            let descriptor = try open(partial, flags: O_WRONLY | O_CREAT | O_EXCL)
            defer { close(descriptor) }
            try data.withUnsafeBytes { bytes in
                try write(bytes, to: descriptor, at: 0)
            }
            try check(fcntl(descriptor, F_BARRIERFSYNC))
            try check(rename(partial.path, url.path))
        } catch {
            unlink(partial.path)
            throw error
        }
        try flushToDrive(folder: folder)
    }

    public static func flushToDrive(folder: URL) throws {
        let descriptor = try open(folder, flags: O_RDONLY | O_DIRECTORY)
        defer { close(descriptor) }
        try flushToDrive(descriptor)
    }

    public static func flushToDrive(_ descriptor: Int32) throws {
        try check(fcntl(descriptor, F_FULLFSYNC))
    }

    public static func open(_ url: URL, flags: Int32) throws -> Int32 {
        let descriptor = Darwin.open(url.path, flags | O_CLOEXEC, 0o644)
        try check(descriptor)
        return descriptor
    }

    public static func write(_ bytes: UnsafeRawBufferPointer, to descriptor: Int32, at offset: Int64) throws {
        var written = 0
        while written < bytes.count {
            let result = pwrite(
                descriptor, bytes.baseAddress?.advanced(by: written), bytes.count - written,
                off_t(offset) + off_t(written))
            if result < 0, errno == EINTR { continue }
            try check(result)
            guard result > 0 else { throw failure(.EIO) }
            written += result
        }
    }

    static func read(_ bytes: UnsafeMutableRawBufferPointer, from descriptor: Int32, at offset: Int64) throws {
        var done = 0
        while done < bytes.count {
            let result = pread(
                descriptor, bytes.baseAddress?.advanced(by: done), bytes.count - done, off_t(offset) + off_t(done))
            if result < 0, errno == EINTR { continue }
            try check(result)
            guard result > 0 else { throw failure(.EIO) }
            done += result
        }
    }

    static func flushToDrive(file: URL) throws {
        let descriptor = try open(file, flags: O_RDONLY)
        defer { close(descriptor) }
        try flushToDrive(descriptor)
    }

    static func move(_ source: URL, to destination: URL) throws {
        try check(rename(source.path, destination.path))
    }

    public static func truncate(_ descriptor: Int32, to size: Int64) throws {
        try check(ftruncate(descriptor, off_t(size)))
    }

    private static func check<Result: BinaryInteger>(_ result: Result) throws {
        guard result < 0 else { return }
        throw failure(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    static func failure(_ code: POSIXErrorCode) -> CocoaError {
        let cocoa: CocoaError.Code =
            switch code {
            case .ENOSPC, .EDQUOT: .fileWriteOutOfSpace
            case .EACCES, .EPERM: .fileWriteNoPermission
            case .EROFS: .fileWriteVolumeReadOnly
            case .EEXIST: .fileWriteFileExists
            case .ENOENT: .fileNoSuchFile
            default: .fileWriteUnknown
            }
        return CocoaError(cocoa, userInfo: [NSUnderlyingErrorKey: POSIXError(code)])
    }
}
