import Foundation
import GlobeDictateCore

enum TranscriptionError: Error {
    /// The sidecar crashed, was restarted or stopped before it answered.
    case interrupted
    /// The sidecar could not transcribe this recording.
    case failed
}

/// A quick guess at a recording that is still going on; "" if there is none.
struct Guess: Equatable {
    var text: String
    var language: String?
    /// The language was heard clearly, so it is worth to be given on.
    var isClear = false
}

/// Runs the Python transcription server and talks to it. Main thread only.
///
/// `start` replaces a running server. Every server is a separate `SidecarProcess`, and events from
/// any but the current one are ignored, so a deliberate kill is never taken for a crash.
final class SidecarTranscriber {
    struct Configuration {
        var python = SidecarRuntime.python
        var script = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
            .appending(path: "sidecar/whisper_server.py", directoryHint: .notDirectory)
        /// Files that the script needs beside it.
        var weights = ["silero_vad_16k.safetensors"]
        var readyTimeout = 120.0
        /// Added to the duration of the recording.
        var replyTimeout = 15.0
    }

    var onReady: () -> Void = {}
    /// The server ended by itself, failed to start or stopped answering; see `failureReason`.
    var onCrash: () -> Void = {}
    /// Used from the next `start`.
    var model: String
    /// Why the last server crashed, for the user. Cleared once a server is ready.
    private(set) var failureReason: String?
    /// The last server started but ended before it was ready; the model's files may be damaged.
    private(set) var failedToLoad = false

    private enum Kind: Equatable {
        case final, guess
        /// Works ahead for the final text, from this position on.
        case preparation(from: Int)

        func isSame(as other: Kind) -> Bool {
            switch (self, other) {
            case (.final, .final), (.guess, .guess), (.preparation, .preparation): true
            default: false
            }
        }
    }

    private struct Request {
        let id: Int
        let kind: Kind
        let timeout: DispatchWorkItem
        let completion: (Result<TranscribeResponse, Error>) -> Void
    }

    private let configuration: Configuration
    private var process: SidecarProcess?
    private var isReady = false
    /// Sent and not answered yet, oldest first: at most one of each kind. The server answers in order, but
    /// lets a guess in before a preparation; a final text waits for no more than the request before it.
    private var requests: [Request] = []
    private var lastID = 0
    private var readyTimeout: DispatchWorkItem?

    init(model: String, configuration: Configuration = Configuration()) {
        self.model = model
        self.configuration = configuration
    }

    convenience init(model: String) {
        self.init(model: model, configuration: Configuration())
    }

    var processIdentifier: Int32? { process?.processIdentifier }

    func start() {
        stop()
        let process = SidecarProcess()
        self.process = process
        process.onLine = { [weak self, weak process] line in
            guard let self, let process, self.process === process else { return }
            handle(line)
        }
        process.onExit = { [weak self, weak process] status in
            guard let self, let process, self.process === process else { return }
            crash(Text.sidecarExited(status))
        }
        do {
            try checkFiles()
            try process.launch(
                configuration.python,
                // -B: a bytecode cache inside the app bundle would break its signature.
                arguments: ["-I", "-B", configuration.script.path, "--model", SidecarRuntime.location(of: model)]
            )
            Log.sidecar.notice("started, pid \(process.processIdentifier)")
            readyTimeout = crash(after: configuration.readyTimeout, Text.sidecarLoadTimeout())
        } catch {
            let reason = (error as? LaunchError)?.reason ?? Text.sidecarStartFailed()
            // Not from inside start(), which the crash handler may call again.
            DispatchQueue.main.async { [weak self, weak process] in
                guard let self, let process, self.process === process else { return }
                crash(reason)
            }
        }
    }

    /// Kills the server without reporting a crash.
    func stop() {
        readyTimeout?.cancel()
        readyTimeout = nil
        process?.kill()
        process = nil
        isReady = false
        let interrupted = requests
        requests = []
        interrupted.forEach { $0.timeout.cancel() }
        interrupted.forEach { $0.completion(.failure(TranscriptionError.interrupted)) }
    }

    /// Transcribes one 16 kHz mono 16-bit WAV. Call after `onReady`, one at a time.
    /// `completion` is called exactly once; deleting the file is up to the caller.
    func transcribe(_ wav: URL, completion: @escaping (Result<String, Error>) -> Void) {
        send(wav, .final) { completion($0.map { $0.text ?? "" }) }
    }

    /// Like `transcribe`, for a guess at a recording that is still going on. May be followed by
    /// `transcribe` before it is answered.
    func guess(_ wav: URL, language: String?, completion: @escaping (Result<Guess, Error>) -> Void) {
        send(wav, .guess, language: language) {
            completion($0.map { Guess(text: $0.text ?? "", language: $0.lang, isClear: $0.clear == true) })
        }
    }

    /// Hands over what was recorded from `position` on, so that the final text has less to wait for. The
    /// answer is where to begin the next time, the same position if there was no whole piece, and the
    /// text up to there.
    func prepare(_ wav: URL, from position: Int, completion: @escaping (Result<PreparedText, Error>) -> Void) {
        send(wav, .preparation(from: position)) {
            // Without an end it is not known what the text belongs to.
            completion($0.map { reply in
                reply.end.map { PreparedText(end: $0, text: reply.settled) } ?? PreparedText(end: position)
            })
        }
    }

    private func send(
        _ wav: URL, _ kind: Kind, language: String? = nil, completion: @escaping (Result<TranscribeResponse, Error>) -> Void
    ) {
        guard let process, isReady, !requests.contains(where: { $0.kind.isSame(as: kind) }) else {
            completion(.failure(TranscriptionError.failed))
            return
        }
        lastID += 1
        let timeout = crash(after: configuration.replyTimeout + duration(of: wav), Text.sidecarNoReply())
        requests.append(Request(id: lastID, kind: kind, timeout: timeout, completion: completion))
        var position: Int?
        if case .preparation(let from) = kind { position = from }
        let request = TranscribeRequest(
            id: lastID, wav: wav.path, isPartial: kind == .guess, language: language, prepareFrom: position
        )
        do {
            try process.send(TranscriberCodec.encode(request))
        } catch {
            // The process is gone; its exit is reported in a moment.
            Log.sidecar.error("request could not be sent")
        }
    }

    // MARK: - Private

    private struct LaunchError: Error {
        let reason: String
    }

    private func checkFiles() throws {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: configuration.python.path) else {
            throw LaunchError(reason: SidecarRuntime.missingPythonReason)
        }
        // Said here, as a server that ends while loading is taken for one with a damaged model.
        let script = configuration.script
        let needed = [script] + configuration.weights.map { script.deletingLastPathComponent().appending(path: $0) }
        for file in needed where !files.fileExists(atPath: file.path) {
            throw LaunchError(reason: Text.sidecarFileMissing(file.lastPathComponent))
        }
    }

    private func handle(_ line: String) {
        guard let reply = TranscriberCodec.decode(line: line) else {
            Log.sidecar.error("undecodable line of \(line.utf8.count) bytes")
            return
        }
        if reply.ready == true {
            guard !isReady else { return }
            readyTimeout?.cancel()
            isReady = true
            failureReason = nil
            failedToLoad = false
            Log.sidecar.notice("ready")
            onReady()
        } else if !isReady {
            if let error = reply.error {
                // Downloading the model again helps only if it is the model.
                let isModel = !configuration.weights.contains { error.contains($0) }
                crash(Text.sidecarLoadFailed(error), mayBeModel: isModel)
            } else {
                Log.sidecar.error("unexpected reply before ready")
            }
        } else if let index = requests.firstIndex(where: {
            $0.id == reply.id || (reply.id == nil && reply.error != nil)
        }) {
            finish(requests.remove(at: index), with: reply)
        } else {
            Log.sidecar.error("reply to an unknown request")
        }
    }

    private func finish(_ request: Request, with reply: TranscribeResponse) {
        request.timeout.cancel()
        if reply.text != nil {
            if request.kind == .final {
                Log.sidecar.notice("transcribed in \(reply.ms ?? -1) ms, \(reply.lang ?? "?", privacy: .public)")
            }
            request.completion(.success(reply))
        } else {
            Log.sidecar.error("reply with \(reply.error == nil ? "no text" : "an error", privacy: .public)")
            request.completion(.failure(TranscriptionError.failed))
        }
    }

    private func crash(_ reason: String, mayBeModel: Bool = true) {
        Log.sidecar.error("crashed: \(reason, privacy: .public)")
        failureReason = reason
        // The identifier is 0 if there was nothing to launch.
        failedToLoad = mayBeModel && !isReady && (processIdentifier ?? 0) != 0
        stop()
        onCrash()
    }

    private func crash(after seconds: Double, _ reason: String) -> DispatchWorkItem {
        let work = DispatchWorkItem { [weak self] in self?.crash(reason) }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        return work
    }

    private func duration(of wav: URL) -> Double {
        let size = (try? wav.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Double(size) / 32_000
    }
}
