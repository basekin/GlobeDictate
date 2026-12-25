import CryptoKit
import Foundation
import GlobeDictateCore

/// Downloads a model into the Hugging Face cache; the only code of the app that uses the network,
/// and only after `start`. An interrupted download goes on where it stopped, even after a relaunch.
@MainActor
final class ModelDownloader {
    enum State: Equatable {
        case idle
        case downloading
        /// Everything has arrived; the hash is being checked.
        case checking
        case failed(DownloadProblem)
        case finished
    }

    let model: ModelDownload
    private(set) var state: State = .idle {
        didSet { if state != oldValue { onChange() } }
    }
    /// Bytes on disk, of `model.size`.
    private(set) var received: Int64 = 0
    /// `state` or `received` changed.
    var onChange: () -> Void = {}

    private let cache: URL
    private let availableSpace: (URL) -> Int64
    private var task: Task<Void, Never>?
    private var activity: NSObjectProtocol?

    init(
        model: ModelDownload = .turbo, cache: URL = WhisperModel.cache,
        availableSpace: @escaping (URL) -> Int64 = ModelDownloader.availableSpace
    ) {
        self.model = model
        self.cache = cache
        self.availableSpace = availableSpace
        received = bytesOnDisk()
    }

    var isRunning: Bool { task != nil }

    /// `repairing` also checks the files that are there already, and replaces the damaged ones.
    func start(repairing: Bool = false) {
        guard task == nil else { return }
        // A sleeping Mac would break the connection.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Model download")
        task = Task {
            var end = State.finished
            do {
                try await download(repairing: repairing)
                Log.app.notice("model downloaded")
            } catch let problem as DownloadProblem {
                Log.app.error("model download: \(String(describing: problem), privacy: .public)")
                end = .failed(problem)
            } catch is CancellationError {
                end = .idle
            } catch {
                Log.app.error("model download: \(error, privacy: .private)")
                end = .failed(.notWritable)
            }
            task = nil
            activity.map(ProcessInfo.processInfo.endActivity)
            activity = nil
            received = bytesOnDisk()
            state = end
        }
        received = bytesOnDisk()
        state = .downloading
    }

    /// Keeps what has arrived, for the next `start`.
    func cancel() {
        task?.cancel()
    }

    // MARK: - Files

    private var repository: URL { WhisperModel.repositoryFolder(model.repository, inCache: cache) }

    private var snapshot: URL {
        repository.appending(path: "snapshots/\(model.revision)", directoryHint: .isDirectory)
    }

    private func destination(of file: ModelDownload.File) -> URL {
        snapshot.appending(path: file.name, directoryHint: .notDirectory)
    }

    private func part(of file: ModelDownload.File) -> URL {
        snapshot.appending(path: "\(file.name).part", directoryHint: .notDirectory)
    }

    private func isComplete(_ file: ModelDownload.File) -> Bool {
        Self.size(of: destination(of: file)) == file.size
    }

    private func bytesOnDisk() -> Int64 {
        model.files.reduce(0) { sum, file in
            sum + (isComplete(file) ? file.size : min(Self.size(of: part(of: file)) ?? 0, file.size))
        }
    }

    private nonisolated static func size(of url: URL) -> Int64? {
        // Hugging Face's own files are links into its `blobs` folder.
        let path = url.resolvingSymlinksInPath().path
        return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
    }

    nonisolated static func availableSpace(at folder: URL) -> Int64 {
        let values = try? folder.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        )
        // The first counts space macOS can free by itself, but is 0 on some volumes.
        if let space = values?.volumeAvailableCapacityForImportantUsage, space > 0 { return space }
        return Int64(values?.volumeAvailableCapacity ?? 0)
    }

    // MARK: - Work

    private func download(repairing: Bool) async throws {
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        if repairing {
            for file in model.files where isComplete(file) {
                if try await !hasRightHash(destination(of: file), file) { try setAside(destination(of: file)) }
            }
        }
        for file in model.files where !isComplete(file) {
            let missing = DiskSpace.shortage(needed: model.size - bytesOnDisk(), available: availableSpace(snapshot))
            guard missing == 0 else { throw DownloadProblem.noSpace(missing: missing) }
            try await fetch(file)
        }
        try nameMainRevision()
    }

    private func fetch(_ file: ModelDownload.File) async throws {
        let part = part(of: file)
        state = .downloading
        let progress = CoalescedMainAction(delay: 0.1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state == .downloading else { return }
                self.received = self.bytesOnDisk()
                self.onChange()
            }
        }
        try await FileDownload(
            url: model.url(of: file), size: file.size, part: part, onProgress: progress.schedule
        ).run()

        guard try await hasRightHash(part, file) else {
            try? FileManager.default.removeItem(at: part)
            throw DownloadProblem.damaged
        }
        let destination = destination(of: file)
        // An incomplete file or a link that leads nowhere may be in the way.
        try setAside(destination)
        guard rename(part.path, destination.path) == 0 else { throw DownloadProblem.notWritable }
    }

    private func hasRightHash(_ url: URL, _ file: ModelDownload.File) async throws -> Bool {
        state = .checking
        let hashing = Task.detached(priority: .userInitiated) { try Self.sha256(of: url) }
        return try await withTaskCancellationHandler {
            try await hashing.value == file.sha256
        } onCancel: {
            hashing.cancel()
        }
    }

    /// Makes room for a new file. The old one may belong to another program, so it is renamed.
    private func setAside(_ url: URL) throws {
        var free = url.appendingPathExtension("damaged")
        var number = 2
        while Self.exists(free) {
            free = url.appendingPathExtension("damaged-\(number)")
            number += 1
        }
        guard rename(url.path, free.path) == 0 || errno == ENOENT else { throw DownloadProblem.notWritable }
    }

    /// Also true for a link that leads nowhere.
    private nonisolated static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Lets other Hugging Face tools find the model by its name; an existing entry stays.
    private func nameMainRevision() throws {
        let main = repository.appending(path: "refs/main", directoryHint: .notDirectory)
        guard !FileManager.default.fileExists(atPath: main.path) else { return }
        try FileManager.default.createDirectory(
            at: main.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(model.revision.utf8).write(to: main)
    }

    private nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: 4 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
