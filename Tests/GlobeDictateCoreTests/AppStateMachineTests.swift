import Foundation
import Testing
@testable import GlobeDictateCore

private let wavA = URL(fileURLWithPath: "/tmp/a.wav")
private let wavB = URL(fileURLWithPath: "/tmp/b.wav")
private let wavC = URL(fileURLWithPath: "/tmp/c.wav")

private func machine(after events: AppEvent...) -> AppStateMachine {
    var m = AppStateMachine()
    for e in events { _ = m.handle(e) }
    return m
}

private func isError(_ state: AppState) -> Bool {
    if case .error(let message) = state { return !message.isEmpty }
    return false
}

// MARK: - Normal flow

@Test func happyPath() {
    var m = AppStateMachine()
    #expect(m.state == .loading)
    #expect(m.handle(.modelReady) == [])
    #expect(m.state == .ready)
    #expect(m.handle(.recordingStarted) == [.showOverlay])
    #expect(m.state == .listening)
    #expect(m.isRecording)
    #expect(m.handle(.recordingFinished(wav: wavA)) == [.transcribe(wavA)])
    #expect(m.state == .transcribing)
    #expect(!m.isRecording)
    #expect(m.handle(.transcriptionSucceeded(text: "merhaba")) == [.insert("merhaba"), .hideOverlay])
    #expect(m.state == .ready)
}

@Test func emptyTextInsertsNothing() {
    var m = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA))
    #expect(m.handle(.transcriptionSucceeded(text: "")) == [.hideOverlay])
    #expect(m.state == .ready)
}

@Test func failedTranscriptionBehavesLikeEmptyText() {
    var m = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA))
    #expect(m.handle(.transcriptionFailed("bad wav")) == [.hideOverlay])
    #expect(m.state == .ready)
}

@Test func cancelHidesOverlay() {
    var m = machine(after: .modelReady, .recordingStarted)
    #expect(m.handle(.recordingCancelled) == [.hideOverlay])
    #expect(m.state == .ready)
    #expect(!m.isRecording)
}

@Test func secondRecordingStartedIsIgnored() {
    var m = machine(after: .modelReady, .recordingStarted)
    #expect(m.handle(.recordingStarted) == [])
    #expect(m.state == .listening)
    #expect(m.isRecording)
}

@Test func finishOrCancelWithoutRecordingChangesNothing() {
    let machines = [
        machine(),
        machine(after: .modelReady),
        machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA)),
        machine(after: .sidecarCrashed, .sidecarCrashed),
    ]
    for var m in machines {
        let before = m.state
        #expect(m.handle(.recordingFinished(wav: wavB)) == [.deleteFile(wavB)])
        #expect(m.handle(.recordingCancelled) == [])
        #expect(m.state == before)
        #expect(!m.isRecording)
    }
}

// MARK: - Recording while loading

@Test func pendingRecordingIsProcessedWhenReady() {
    var m = AppStateMachine()
    #expect(m.handle(.recordingStarted) == [.showOverlay])
    #expect(m.state == .loading)
    #expect(m.isRecording)
    // The overlay stays visible until the text is inserted.
    #expect(m.handle(.recordingFinished(wav: wavA)) == [])
    #expect(m.state == .loading)
    #expect(m.handle(.modelReady) == [.transcribe(wavA)])
    #expect(m.state == .transcribing)
    #expect(m.handle(.transcriptionSucceeded(text: "x")) == [.insert("x"), .hideOverlay])
    #expect(m.state == .ready)
}

@Test func modelReadyWhileRecordingStartsListening() {
    var m = machine(after: .recordingStarted)
    #expect(m.handle(.modelReady) == [])
    #expect(m.state == .listening)
    #expect(m.handle(.recordingFinished(wav: wavA)) == [.transcribe(wavA)])
}

@Test func twoRecordingsDuringLoadingAreProcessedInOrder() {
    var m = machine(after: .recordingStarted, .recordingFinished(wav: wavA), .recordingStarted)
    #expect(m.handle(.recordingFinished(wav: wavB)) == [])
    #expect(m.handle(.modelReady) == [.transcribe(wavA)])
    #expect(m.handle(.transcriptionSucceeded(text: "bir")) == [.insert("bir"), .transcribe(wavB)])
    #expect(m.state == .transcribing)
    #expect(m.handle(.transcriptionSucceeded(text: "iki")) == [.insert("iki"), .hideOverlay])
    #expect(m.state == .ready)
}

@Test func modelReadyWithPendingWhileRecordingAgain() {
    var m = machine(after: .recordingStarted, .recordingFinished(wav: wavA))
    #expect(m.handle(.recordingStarted) == [.showOverlay])
    #expect(m.handle(.modelReady) == [.transcribe(wavA)])
    #expect(m.state == .transcribing)
    #expect(m.isRecording)
}

@Test func cancelWhileLoadingHidesOverlayOnlyWithoutPending() {
    var idle = machine(after: .recordingStarted)
    #expect(idle.handle(.recordingCancelled) == [.hideOverlay])
    #expect(idle.state == .loading)

    var waiting = machine(after: .recordingStarted, .recordingFinished(wav: wavA), .recordingStarted)
    #expect(waiting.handle(.recordingCancelled) == [])
    #expect(waiting.handle(.modelReady) == [.transcribe(wavA)])
}

// MARK: - Recording while transcribing

@Test func recordingDuringTranscriptionIsQueued() {
    var m = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA))
    #expect(m.handle(.recordingStarted) == [.showOverlay])
    #expect(m.state == .transcribing)
    #expect(m.isRecording)
    #expect(m.handle(.recordingFinished(wav: wavB)) == [])
    #expect(m.state == .transcribing)
    #expect(m.handle(.transcriptionSucceeded(text: "bir")) == [.insert("bir"), .transcribe(wavB)])
    #expect(m.state == .transcribing)
    #expect(m.handle(.transcriptionSucceeded(text: "iki")) == [.insert("iki"), .hideOverlay])
    #expect(m.state == .ready)
}

@Test func twoRecordingsDuringTranscriptionAreProcessedInOrder() {
    var m = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA),
                    .recordingStarted, .recordingFinished(wav: wavB), .recordingStarted)
    #expect(m.handle(.recordingFinished(wav: wavC)) == [])
    #expect(m.handle(.transcriptionSucceeded(text: "bir")) == [.insert("bir"), .transcribe(wavB)])
    // A failure moves on to the next recording too.
    #expect(m.handle(.transcriptionFailed("x")) == [.transcribe(wavC)])
    #expect(m.handle(.transcriptionSucceeded(text: "üç")) == [.insert("üç"), .hideOverlay])
    #expect(m.state == .ready)
}

@Test func transcriptionEndingWhileRecordingReturnsToListening() {
    let transcribing = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA),
                               .recordingStarted)
    var succeeded = transcribing
    #expect(succeeded.handle(.transcriptionSucceeded(text: "bir")) == [.insert("bir")])
    #expect(succeeded.state == .listening)
    #expect(succeeded.isRecording)
    #expect(succeeded.handle(.recordingFinished(wav: wavB)) == [.transcribe(wavB)])

    var failed = transcribing
    #expect(failed.handle(.transcriptionFailed("x")) == [])
    #expect(failed.state == .listening)
}

@Test func cancelDuringTranscriptionKeepsOverlay() {
    var m = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA),
                    .recordingStarted)
    #expect(m.handle(.recordingCancelled) == [])
    #expect(m.state == .transcribing)
    #expect(m.handle(.transcriptionSucceeded(text: "bir")) == [.insert("bir"), .hideOverlay])
}

// MARK: - Crashes

@Test func crashDuringTranscriptionRecovers() {
    var m = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA))
    #expect(m.handle(.sidecarCrashed) == [.restartSidecar, .hideOverlay])
    #expect(m.state == .loading)
    // The in-flight recording is dropped, not retried.
    #expect(m.handle(.modelReady) == [])
    #expect(m.state == .ready)
}

@Test func crashWhileIdleRestartsWithoutTouchingOverlay() {
    var m = machine(after: .modelReady)
    #expect(m.handle(.sidecarCrashed) == [.restartSidecar])
    #expect(m.state == .loading)
}

@Test func crashKeepsPendingRecording() {
    var m = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA),
                    .recordingStarted, .recordingFinished(wav: wavB))
    #expect(m.handle(.sidecarCrashed) == [.restartSidecar])
    #expect(m.state == .loading)
    #expect(m.handle(.modelReady) == [.transcribe(wavB)])
}

@Test func crashKeepsAllQueuedRecordingsInOrder() {
    var m = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA),
                    .recordingStarted, .recordingFinished(wav: wavB),
                    .recordingStarted, .recordingFinished(wav: wavC))
    #expect(m.handle(.sidecarCrashed) == [.restartSidecar])
    #expect(m.handle(.modelReady) == [.transcribe(wavB)])
    #expect(m.handle(.transcriptionSucceeded(text: "iki")) == [.insert("iki"), .transcribe(wavC)])
    #expect(m.handle(.transcriptionSucceeded(text: "üç")) == [.insert("üç"), .hideOverlay])
}

@Test func crashKeepsActiveRecording() {
    var m = machine(after: .modelReady, .recordingStarted)
    #expect(m.handle(.sidecarCrashed) == [.restartSidecar])
    #expect(m.state == .loading)
    #expect(m.isRecording)
    #expect(m.handle(.recordingFinished(wav: wavA)) == [])
    #expect(m.handle(.modelReady) == [.transcribe(wavA)])
}

@Test func secondCrashGoesToError() {
    var m = machine(after: .sidecarCrashed)
    #expect(m.state == .loading)
    #expect(m.handle(.sidecarCrashed) == [.hideOverlay])
    #expect(isError(m.state))
    #expect(m.handle(.sidecarCrashed) == [])
    #expect(isError(m.state))
}

@Test func secondCrashDiscardsPendingAndActiveRecording() {
    var m = machine(after: .recordingStarted, .recordingFinished(wav: wavA), .recordingStarted,
                    .sidecarCrashed)
    #expect(m.handle(.sidecarCrashed) == [.deleteFile(wavA), .hideOverlay])
    #expect(isError(m.state))
    #expect(!m.isRecording)
    // The recorder was still running; its file has no use any more.
    #expect(m.handle(.recordingFinished(wav: wavB)) == [.deleteFile(wavB)])
}

@Test func secondCrashDeletesAllQueuedRecordingsInOrder() {
    var m = machine(after: .recordingStarted, .recordingFinished(wav: wavA),
                    .recordingStarted, .recordingFinished(wav: wavB), .sidecarCrashed)
    #expect(m.handle(.sidecarCrashed) == [.deleteFile(wavA), .deleteFile(wavB), .hideOverlay])
    #expect(isError(m.state))
    // Nothing deleted is transcribed after a restart.
    #expect(m.handle(.userRestart) == [.restartSidecar])
    #expect(m.handle(.modelReady) == [])
    #expect(m.state == .ready)
}

@Test func modelReadyResetsCrashCounter() {
    var m = machine(after: .modelReady, .sidecarCrashed, .modelReady)
    #expect(m.handle(.sidecarCrashed) == [.restartSidecar])
    #expect(m.state == .loading)
}

@Test func recordingStartedInErrorIsIgnored() {
    var m = machine(after: .sidecarCrashed, .sidecarCrashed)
    #expect(m.handle(.recordingStarted) == [])
    #expect(isError(m.state))
    #expect(!m.isRecording)
}

// MARK: - User restart

@Test func userRestartFromErrorResetsCrashCounter() {
    var m = machine(after: .sidecarCrashed, .sidecarCrashed)
    #expect(m.handle(.userRestart) == [.restartSidecar])
    #expect(m.state == .loading)
    #expect(m.handle(.sidecarCrashed) == [.restartSidecar])
    #expect(m.state == .loading)
    #expect(m.handle(.sidecarCrashed) == [.hideOverlay])
    #expect(isError(m.state))
}

@Test func userRestartWhileIdle() {
    var ready = machine(after: .modelReady)
    #expect(ready.handle(.userRestart) == [.restartSidecar])
    #expect(ready.state == .loading)

    var loading = machine(after: .sidecarCrashed)
    #expect(loading.handle(.userRestart) == [.restartSidecar])
    #expect(loading.handle(.sidecarCrashed) == [.restartSidecar])
}

@Test func userRestartDropsInFlightButKeepsPendingAndRecording() {
    var inFlight = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA))
    #expect(inFlight.handle(.userRestart) == [.restartSidecar, .hideOverlay])
    #expect(inFlight.handle(.modelReady) == [])

    var busy = machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA),
                       .recordingStarted, .recordingFinished(wav: wavB), .recordingStarted)
    #expect(busy.handle(.userRestart) == [.restartSidecar])
    #expect(busy.state == .loading)
    #expect(busy.isRecording)
    #expect(busy.handle(.modelReady) == [.transcribe(wavB)])

    var listening = machine(after: .modelReady, .recordingStarted)
    #expect(listening.handle(.userRestart) == [.restartSidecar])
    #expect(listening.isRecording)
    #expect(listening.handle(.modelReady) == [])
    #expect(listening.state == .listening)
}

// MARK: - Rest

@Test func anIdleModelRestsAndTheAppStaysReady() {
    var m = machine(after: .modelReady)
    #expect(m.isModelIdle)
    #expect(m.handle(.restDue) == [.stopSidecar])
    #expect(m.state == .ready)
    #expect(m.isResting && !m.isModelIdle)
    #expect(m.handle(.restDue) == [])
    #expect(m.handle(.modelReady) == [])
    #expect(m.handle(.sidecarCrashed) == [])
    #expect(m.state == .ready && m.isResting)
}

@Test func nothingButAnIdleModelRests() {
    let machines = [
        machine(),
        machine(after: .recordingStarted, .recordingFinished(wav: wavA)),
        machine(after: .modelReady, .recordingStarted),
        machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA)),
        machine(after: .modelReady, .sidecarCrashed),
        machine(after: .sidecarCrashed, .sidecarCrashed),
        machine(after: .modelReady, .restDue, .recordingStarted),
        machine(after: .modelReady, .restDue, .recordingStarted, .recordingCancelled),
    ]
    for var m in machines {
        let before = m.state
        #expect(!m.isModelIdle)
        #expect(m.handle(.restDue) == [])
        #expect(m.state == before)
        #expect(!m.isResting)
    }
}

@Test func aPressAtRestRecordsAtOnceAndBringsTheModelBack() {
    var m = machine(after: .modelReady, .restDue)
    // The recording comes first.
    #expect(m.handle(.recordingStarted) == [.showOverlay, .restartSidecar])
    #expect(m.isRecording && !m.isResting)
    var early = m
    #expect(m.handle(.modelReady) == [])
    #expect(m.state == .listening)
    #expect(m.handle(.recordingFinished(wav: wavA)) == [.transcribe(wavA)])

    // Released before the model is there.
    #expect(early.handle(.recordingFinished(wav: wavA)) == [])
    #expect(early.isWorking)
    // Another one meanwhile does not start it again.
    #expect(early.handle(.recordingStarted) == [.showOverlay])
    #expect(early.handle(.recordingFinished(wav: wavB)) == [])
    #expect(early.handle(.modelReady) == [.transcribe(wavA)])
    #expect(early.handle(.transcriptionSucceeded(text: "bir")) == [.insert("bir"), .transcribe(wavB)])
    #expect(early.handle(.transcriptionSucceeded(text: "iki")) == [.insert("iki"), .hideOverlay])
    #expect(early.isModelIdle)
}

@Test func aShortTapAtRestLoadsTheModelWithoutMore() {
    var m = machine(after: .modelReady, .restDue, .recordingStarted)
    #expect(m.handle(.recordingCancelled) == [.hideOverlay])
    #expect(m.handle(.modelReady) == [])
    #expect(m.isModelIdle)
    #expect(m.handle(.restDue) == [.stopSidecar])
}

@Test func aFailedStartAfterARestIsTreatedAsAnyOther() {
    var m = machine(after: .modelReady, .restDue, .recordingStarted, .recordingFinished(wav: wavA))
    #expect(m.handle(.sidecarCrashed) == [.restartSidecar])
    #expect(m.handle(.sidecarCrashed) == [.deleteFile(wavA), .hideOverlay])
    #expect(isError(m.state))
}

@Test func userRestartEndsTheRest() {
    var m = machine(after: .modelReady, .restDue)
    #expect(m.handle(.userRestart) == [.restartSidecar])
    #expect(m.state == .loading && !m.isResting)
    #expect(m.handle(.recordingStarted) == [.showOverlay])
}

// MARK: - Late events

@Test func lateModelReadyIsIgnored() {
    let machines = [
        machine(after: .modelReady),
        machine(after: .modelReady, .recordingStarted),
        machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA)),
        machine(after: .modelReady, .recordingStarted, .recordingFinished(wav: wavA),
                .recordingStarted, .recordingFinished(wav: wavB)),
        machine(after: .sidecarCrashed, .sidecarCrashed),
    ]
    for var m in machines {
        let before = m
        #expect(m.handle(.modelReady) == [])
        #expect(m.state == before.state)
        #expect(m.isRecording == before.isRecording)
    }
    // The queued recording is still transcribed after a late modelReady.
    var queued = machines[3]
    _ = queued.handle(.modelReady)
    #expect(queued.handle(.transcriptionSucceeded(text: "bir")) == [.insert("bir"), .transcribe(wavB)])
}

@Test func lateTranscriptionResultIsIgnored() {
    let machines = [
        machine(after: .recordingStarted, .recordingFinished(wav: wavA)),
        machine(after: .modelReady),
        machine(after: .modelReady, .recordingStarted),
        machine(after: .sidecarCrashed, .sidecarCrashed),
    ]
    for var m in machines {
        let before = m
        #expect(m.handle(.transcriptionSucceeded(text: "geç")) == [])
        #expect(m.handle(.transcriptionFailed("late")) == [])
        #expect(m.state == before.state)
        #expect(m.isRecording == before.isRecording)
    }
    // The pending recording survives a late result.
    var loading = machines[0]
    _ = loading.handle(.transcriptionSucceeded(text: "geç"))
    #expect(loading.handle(.modelReady) == [.transcribe(wavA)])
}
