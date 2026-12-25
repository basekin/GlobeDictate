import Foundation

enum SingleInstance {
    /// False if another copy is running. The lock is held until this process ends, however it ends.
    static func acquire() -> Bool {
        let folder = URL.applicationSupportDirectory.appending(path: AppFolder.name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.appending(path: "app.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            Log.app.error("lock file could not be opened")
            return true
        }
        return flock(descriptor, LOCK_EX | LOCK_NB) == 0
    }
}
