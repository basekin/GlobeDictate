import Foundation
import GlobeDictateCore

/// The folder with the dictations that are kept on the user's wish. For the user only, not in backups,
/// and cleaned by age and size.
struct KeptDictations {
    static let sizeLimit = 500_000_000
    private static let longestAge: TimeInterval = 7 * 86_400
    private static let audio = "audio.wav"
    private static let events = "events.jsonl"

    private enum Problem: Error {
        case folder
    }

    let root: URL
    var sizeLimit = Self.sizeLimit
    /// Replaced in tests.
    var write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .withoutOverwriting) }

    init(
        root: URL = .applicationSupportDirectory.appending(path: AppFolder.name + "/recordings", directoryHint: .isDirectory),
        sizeLimit: Int = Self.sizeLimit
    ) {
        self.root = root
        self.sizeLimit = sizeLimit
    }

    // MARK: - Writing

    /// Never throws: an error costs only this copy of the dictation.
    func keep(_ journal: DictationJournal) {
        do {
            try prepareRoot()
            let folder = try makeFolder(for: journal.date)
            do {
                if let samples = journal.audio {
                    try save(WAVWriter.data(samples: samples, sampleRate: 16_000), as: Self.audio, in: folder)
                }
                var lines = Data()
                for line in try journal.lines() { lines += line + [UInt8(ascii: "\n")] }
                try save(lines, as: Self.events, in: folder)
            } catch {
                delete(folder.lastPathComponent)
                throw error
            }
        } catch {
            let isFull = (error as? CocoaError)?.code == .fileWriteOutOfSpace
            Log.app.error("dictation not kept: \(isFull ? "disk-full" : "error", privacy: .public)")
        }
        clean()
    }

    private func save(_ data: Data, as name: String, in folder: URL) throws {
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        try write(data, file)
        guard chmod(file.path, 0o600) == 0 else { throw Problem.folder }
    }

    private func prepareRoot() throws {
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = mkdir(path(root), 0o700)
        // Not a link to somewhere else, and nobody else's.
        guard isOwnFolder(path(root)), chmod(path(root), 0o700) == 0 else { throw Problem.folder }
        var values = URLResourceValues(), folder = root
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    private func makeFolder(for date: Date) throws -> URL {
        let name = Self.name(of: date)
        for number in 1...100 {
            let folder = root.appending(path: number == 1 ? name : "\(name)-\(number)", directoryHint: .isDirectory)
            if mkdir(path(folder), 0o700) == 0 { return folder }
            guard errno == EEXIST else { throw errno == ENOSPC ? CocoaError(.fileWriteOutOfSpace) : Problem.folder }
        }
        throw Problem.folder
    }

    // MARK: - Cleaning

    /// Deletes what is too old, and then the oldest until the rest fits. Only folders with a name that
    /// this app gives, and in them only its own files; no link is followed.
    func clean(now: Date = .now) {
        guard isOwnFolder(path(root)) else { return }
        var kept: [(name: String, date: Date, size: Int)] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path(root))) ?? [] {
            guard let date = Self.date(of: name), isOwnFolder(path(root) + "/" + name) else { continue }
            if now.timeIntervalSince(date) > Self.longestAge {
                delete(name)
            } else {
                kept.append((name, date, size(of: name)))
            }
        }
        kept.sort { ($0.date, $0.name.count, $0.name) < ($1.date, $1.name.count, $1.name) }
        var total = kept.reduce(0) { $0 + $1.size }
        for folder in kept where total > sizeLimit {
            delete(folder.name)
            total -= folder.size
        }
    }

    /// From folder to folder by descriptor, so that nothing can be exchanged for a link on the way. A
    /// folder with other files in it stays, without ours.
    private func delete(_ name: String) {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let rootDescriptor = open(path(root), flags)
        guard rootDescriptor >= 0 else { return }
        defer { close(rootDescriptor) }
        let folder = openat(rootDescriptor, name, flags)
        guard folder >= 0 else { return }
        for file in [Self.audio, Self.events, ".DS_Store"] { unlinkat(folder, file, 0) }
        close(folder)
        if unlinkat(rootDescriptor, name, AT_REMOVEDIR) != 0 { Log.app.error("a kept dictation could not be deleted") }
    }

    private func size(of name: String) -> Int {
        [Self.audio, Self.events].reduce(0) { total, file in
            var info = stat()
            return lstat(path(root) + "/" + name + "/" + file, &info) == 0 ? total + Int(info.st_size) : total
        }
    }

    private func isOwnFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
    }

    /// Without a slash at the end, which would follow a link.
    private func path(_ url: URL) -> String { url.path(percentEncoded: false).replacing(#/\/+$/#, with: "") }

    // MARK: - Names

    private static func format(_ zone: TimeZone) -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        format.isLenient = false
        return format
    }

    /// The local date and time.
    static func name(of date: Date) -> String { format(.current).string(from: date) }

    /// nil if the app gives no such names. A local time that a clock change left out is a date as well:
    /// the user may have been elsewhere.
    static func date(of name: String, in zone: TimeZone = .current) -> Date? {
        guard let match = name.wholeMatch(of: #/(\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2})(-\d{1,3})?/#),
              let date = format(.gmt).date(from: String(match.1)) else { return nil }
        let guess = date - TimeInterval(zone.secondsFromGMT(for: date))
        return date - TimeInterval(zone.secondsFromGMT(for: guess))
    }
}

/// Keeps dictations if the user has switched it on by hand; otherwise it does nothing but clean up what
/// was kept before. Main thread only; files are handled on a queue of its own.
@MainActor
final class DictationKeeper {
    /// Quitting does not wait for longer.
    private static let longestWait = 2.0

    private let store: KeptDictations
    private let isOn: () -> Bool
    private let queue = DispatchQueue(label: "local.globedictate.keeping", qos: .utility)
    private let work = DispatchGroup()

    init(store: KeptDictations = KeptDictations(), isOn: @escaping () -> Bool = { KeepRecordingsSetting.isOn() }) {
        self.store = store
        self.isOn = isOn
    }

    /// For the dictation that begins; nil if it is not to be kept. Without `close` it is forgotten.
    func begin(_ details: @autoclosure () -> [String: Any]) -> DictationJournal? {
        guard isOn() else { return nil }
        let store = store, queue = queue, work = work
        return DictationJournal(date: .now, details: details()) { journal in
            queue.async(group: work) { store.keep(journal) }
        }
    }

    func cleanUp() {
        queue.async(group: work) { [store] in store.clean() }
    }

    func dictationEnded() { cleanUp() }

    /// Before quitting.
    func finish() { _ = work.wait(timeout: .now() + Self.longestWait) }
}
