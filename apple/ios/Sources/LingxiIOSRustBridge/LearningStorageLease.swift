#if canImport(Darwin)
import Darwin
import Foundation

public enum IOSLearningStorageLeaseError: Error, Equatable, Sendable {
    case busy
    case unavailable(String)
}

/// One fixed inode coordinates every native owner of a learning directory.
final class IOSLearningStorageLease {
    private static let fileName = ".lingxi-learning.lock"
    private let descriptor: Int32

    init(directoryPath: String) throws(IOSLearningStorageLeaseError) {
        let path = URL(fileURLWithPath: directoryPath, isDirectory: true)
            .appendingPathComponent(Self.fileName, isDirectory: false).path
        let descriptor = path.withCString {
            open($0, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        }
        guard descriptor >= 0 else {
            throw .unavailable(String(cString: strerror(errno)))
        }
        guard fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else {
            let detail = String(cString: strerror(errno))
            close(descriptor)
            throw .unavailable(detail)
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK || code == EAGAIN {
                throw .busy
            }
            throw .unavailable(String(cString: strerror(code)))
        }
        self.descriptor = descriptor
    }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
#endif
