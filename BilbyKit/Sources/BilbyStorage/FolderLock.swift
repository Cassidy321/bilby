import Darwin
import Foundation

public final class FolderLock: Sendable {
    private let descriptor: Int32

    public init?(_ folder: URL, waiting: Bool = false) throws {
        descriptor = try DurableFile.open(folder, flags: O_RDONLY | O_DIRECTORY)
        guard flock(descriptor, waiting ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 || errno != EWOULDBLOCK else { return nil }
    }

    deinit { close(descriptor) }
}
