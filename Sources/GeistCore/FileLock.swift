import Foundation

struct FileLock {
    private let file: Int32

    init?(path: String, waiting: Bool) {
        file = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        guard flock(file, waiting ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
            close(file)
            return nil
        }
    }

    func unlock() { close(file) }
}
