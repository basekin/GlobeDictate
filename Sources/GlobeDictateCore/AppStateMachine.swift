import Foundation

public enum AppState: Equatable, Sendable {
    case loading, ready, listening, transcribing, error(String)
}

public enum AppEvent: Sendable {
    case modelReady
    case recordingStarted
    case recordingFinished(wav: URL)
    case recordingCancelled
    case transcriptionSucceeded(text: String)
    case transcriptionFailed(String)
    case sidecarCrashed
    case userRestart
    /// The model was not used for a long time.
    case restDue
}

public enum AppEffect: Equatable, Sendable {
    case transcribe(URL)
    case insert(String)
    /// Starts it if it is not running.
    case restartSidecar
    /// Frees the model's memory.
    case stopSidecar
    case deleteFile(URL)
    case showOverlay
    case hideOverlay
}

/// Decides what the app does next; the app layer feeds events and runs the returned effects in order.
///
/// Recording is orthogonal to `state`: the user may record while the model loads or an earlier
/// recording is transcribed. Finished recordings then wait in `pending`
/// and are transcribed in order; none is ever replaced.
///
/// A model that rests is not in memory, but the app is as `ready` as with it: the next recording begins
/// at once and brings the model back, as if the app had just been opened.
///
/// The app layer deletes a WAV it was told to `.transcribe`. `.deleteFile` is only
/// emitted for recordings that are never handed over.
public struct AppStateMachine: Sendable {
    public private(set) var state: AppState = .loading
    public private(set) var isRecording = false
    /// The model is not in memory, on purpose. Only in the state `ready`.
    public private(set) var isResting = false
    private var pending: [URL] = []
    /// Set by a crash, cleared by `.modelReady`: a second crash in between is an error.
    private var crashedSinceReady = false

    public init() {}

    public mutating func handle(_ e: AppEvent) -> [AppEffect] {
        switch (state, e) {
        case (.loading, .modelReady):
            crashedSinceReady = false
            return startNextWork()
        case (_, .modelReady):
            return []

        case (.error, .recordingStarted):
            return []
        case (_, .recordingStarted):
            guard !isRecording else { return [] }
            isRecording = true
            if isResting {
                isResting = false
                state = .loading
                // The microphone comes with the overlay and must not wait for the start of a process.
                return [.showOverlay, .restartSidecar]
            }
            if state == .ready { state = .listening }
            return [.showOverlay]

        case (_, .recordingFinished(let wav)) where !isRecording:
            return [.deleteFile(wav)]
        case (.listening, .recordingFinished(let wav)):
            isRecording = false
            state = .transcribing
            return [.transcribe(wav)]
        case (_, .recordingFinished(let wav)):
            isRecording = false
            pending.append(wav)
            return []

        case (_, .recordingCancelled):
            guard isRecording else { return [] }
            isRecording = false
            if state == .listening { state = .ready }
            return isWorking ? [] : [.hideOverlay]

        case (.transcribing, .transcriptionSucceeded(let text)):
            return (text.isEmpty ? [] : [.insert(text)]) + finishTranscription()
        case (.transcribing, .transcriptionFailed):
            return finishTranscription()
        case (_, .transcriptionSucceeded), (_, .transcriptionFailed):
            return []

        case (.error, .sidecarCrashed):
            return []
        case (_, .sidecarCrashed) where isResting:
            return []
        case (_, .sidecarCrashed) where crashedSinceReady:
            let discarded = pending
            pending = []
            isRecording = false
            state = .error(Text.sidecarClosed())
            return discarded.map { .deleteFile($0) } + [.hideOverlay]
        case (_, .sidecarCrashed):
            crashedSinceReady = true
            return restart()

        case (_, .userRestart):
            crashedSinceReady = false
            return restart()

        case (.ready, .restDue) where !isResting:
            isResting = true
            return [.stopSidecar]
        case (_, .restDue):
            return []
        }
    }

    /// There is speech that has not become text yet.
    public var isWorking: Bool {
        isRecording || !pending.isEmpty || state == .transcribing
    }

    /// The model is in memory and has nothing to do.
    public var isModelIdle: Bool { state == .ready && !isResting }

    /// Drops an in-flight transcription; queued and active recordings carry over.
    private mutating func restart() -> [AppEffect] {
        let wasWorking = isWorking
        state = .loading
        isResting = false
        return [.restartSidecar] + (wasWorking && !isWorking ? [.hideOverlay] : [])
    }

    private mutating func finishTranscription() -> [AppEffect] {
        let next = startNextWork()
        return isWorking ? next : next + [.hideOverlay]
    }

    /// The model is free: hand over the oldest pending recording, or follow the user's current activity.
    private mutating func startNextWork() -> [AppEffect] {
        if !pending.isEmpty {
            state = .transcribing
            return [.transcribe(pending.removeFirst())]
        }
        state = isRecording ? .listening : .ready
        return []
    }
}
