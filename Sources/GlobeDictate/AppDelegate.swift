import AppKit
import AVFoundation
import Carbon
import GlobeDictateCore

/// Connects the hotkey, recorder, sidecar and inserter through `AppStateMachine`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static var noMicrophoneAccess: String { Text.noMicrophoneAccess() }

    private let hotkeyMonitor = HotkeyMonitor()
    private let recorder = AudioRecorder()
    private let transcriber = SidecarTranscriber(model: WhisperModel.selected.rawValue)
    private let inserter = TextInserter()
    private let mask = LandMask.bundled()
    private lazy var statusItem = StatusItemController(mask: mask)
    private let permissionsWindow = PermissionsWindow()
    private let modelWindow = ModelWindow(downloader: ModelDownloader())
    /// Nothing works until the user has downloaded the model or chosen one that is there.
    private var isModelMissing = !WhisperModel.selected.isDownloaded
    private var overlay: OverlayPresenting = NoOverlay()

    private var hotkey = HotkeyStateMachine()
    private var machine = AppStateMachine()
    private var waitingEvents: [AppEvent] = []
    private var isHandlingEvents = false

    private lazy var liveTyping = LiveTyping(inserter: inserter, surroundings: .init(
        conditions: { [weak self] in self?.liveConditions },
        audio: { [recorder] in recorder.audio },
        makeTyper: { [hotkeyMonitor] in
            LiveTyper(system: TypingSystem(
                hotkeyCode: hotkeyMonitor.keyCode,
                hotkeyPresses: { [pressCount = hotkeyMonitor.pressCount] in pressCount.withLock { $0 } }
            ).typerSystem)
        },
        guess: { [transcriber] in transcriber.guess($0, language: $1, completion: $2) }
    ))

    private var hotkeyProblem: String?
    /// The last thing that went wrong with a dictation; cleared when the next one starts.
    private var dictationProblem: String?
    private var activity: NSObjectProtocol?
    private var terminationSignal: DispatchSourceSignal?

    // MARK: - Life cycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        TemporaryRecordings.deleteAll()
        quitCleanlyOnTerminationSignal()
        connect()
        do {
            try hotkeyMonitor.start()
        } catch {
            hotkeyProblem = error.localizedDescription
        }
        if isModelMissing {
            showModelWindow()
        } else {
            startWithModel()
        }
        prepareRecorder()
        updateStatus()
        // Last, so that the hotkey and the model do not wait for the graphics.
        prepareOverlay()
    }

    /// The first steps that make sense only once there is a model.
    private func startWithModel() {
        transcriber.start()
        if !Permission.allGranted { permissionsWindow.show() }
    }

    /// Only the default model can be downloaded.
    private var isModelRepairable: Bool {
        guard case .error = machine.state else { return false }
        return transcriber.failedToLoad && transcriber.model == WhisperModel.turbo.rawValue
    }

    private func showModelWindow() {
        modelWindow.show(isModelMissing ? .firstDownload : .repair)
    }

    private func modelArrived() {
        guard isModelMissing else {
            if isModelRepairable { send(.userRestart) }
            return
        }
        isModelMissing = false
        startWithModel()
        overlay.playStartup()
        updateStatus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        recorder.discard()
        transcriber.stop()
        inserter.restoreNow()
        liveTyping.quit()
        TemporaryRecordings.deleteAll()
        Log.app.notice("quit")
    }

    private func prepareOverlay() {
        guard let mask else { return }
        do {
            overlay = OverlayPanel(renderer: try GlobeRenderer(mask: mask))
            overlay.onStartup = { [weak self] phase in self?.statusItem.follow(phase) }
            overlay.landingSite = { [weak self] in self?.statusItem.landingSite }
            if !isModelMissing { overlay.playStartup() }
        } catch {
            Log.app.error("no overlay: \(error, privacy: .public)")
        }
    }

    private func connect() {
        hotkeyMonitor.onEvent = { [weak self] event in self?.handle(event) }
        hotkeyMonitor.isTypingLive = { [weak self] in self?.liveTyping.isActive == true }
        hotkeyMonitor.onRegistrationChange = { [weak self] error in
            self?.hotkeyProblem = error?.localizedDescription
            self?.updateStatus()
        }
        recorder.onFeatures = { [weak self] features in
            self?.overlay.update(features)
            self?.statusItem.update(features)
        }
        recorder.onLost = { [weak self] error in self?.report(error.localizedDescription) }
        transcriber.onReady = { [weak self] in self?.send(.modelReady) }
        transcriber.onCrash = { [weak self] in self?.send(.sidecarCrashed) }
        inserter.onMissingPermission = { [weak self] in
            self?.report(Text.noAccessibility())
            self?.permissionsWindow.show()
        }
        inserter.onProblem = { [weak self] problem in self?.report(problem) }
        permissionsWindow.onGranted = { [weak self] permission in
            if permission == .microphone { self?.microphoneGranted() }
        }
        modelWindow.onFinished = { [weak self] in self?.modelArrived() }
        statusItem.onDownloadModel = { [weak self] in self?.showModelWindow() }
        statusItem.onOpen = { [weak self] in self?.hotkeyMonitor.retryRegistration() }
        statusItem.onSelectModel = { [weak self] model in self?.select(model) }
        statusItem.onToggleLiveTyping = { LiveTypingSetting.isOn.toggle() }
        statusItem.onToggleLaunchAtLogin = { [weak self] in self?.toggleLaunchAtLogin() }
        statusItem.onCheckPermissions = { [weak self] in self?.permissionsWindow.show() }
        statusItem.onRestart = { [weak self] in self?.send(.userRestart) }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    /// `kill` and the build script end the app this way.
    private func quitCleanlyOnTerminationSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        terminationSignal = source
    }

    @objc private func didWake() {
        recorder.reset()
        prepareRecorder()
    }

    private func prepareRecorder() {
        if Permission.microphone.isGranted { recorder.prepare() }
    }

    private func microphoneGranted() {
        if dictationProblem == Self.noMicrophoneAccess { dictationProblem = nil }
        prepareRecorder()
        updateStatus()
    }

    // MARK: - State

    /// Runs an event and its effects to the end before the next one, even if an effect sends it.
    private func send(_ event: AppEvent) {
        waitingEvents.append(event)
        guard !isHandlingEvents else { return }
        isHandlingEvents = true
        let previous = machine.state
        while !waitingEvents.isEmpty {
            let effects = machine.handle(waitingEvents.removeFirst())
            if !machine.isRecording { overlay.think() }
            effects.forEach(run)
            if case .error = machine.state, recorder.isRecording {
                recorder.discard()
                _ = liveTyping.recordingEnded()
                reportLostDictation()
            }
        }
        isHandlingEvents = false
        if machine.state == .ready { overlay.finishStartup() }
        if machine.state != previous {
            Log.app.notice("state: \(String(describing: self.machine.state), privacy: .public)")
        }
        updateActivity()
        updateStatus()
    }

    private func run(_ effect: AppEffect) {
        switch effect {
        case .transcribe(let wav): transcribe(wav)
        case .insert(let text): liveTyping.insert(text)
        case .restartSidecar: transcriber.start()
        case .deleteFile(let wav):
            liveTyping.forget(wav)
            TemporaryRecordings.delete(wav)
            reportLostDictation()
        case .showOverlay:
            // The machine has accepted the recording. The microphone comes first, as showing the
            // overlay takes a moment. Voice features arrive on main, so not before the overlay is there.
            startRecorder()
            liveTyping.whenTyped(nil)
            overlay.show()
        case .hideOverlay:
            // Once the globe is gone, the text is complete and Enter is safe.
            liveTyping.whenTyped { [weak self] in self?.overlay.hide() }
        }
    }

    private func transcribe(_ wav: URL) {
        transcriber.transcribe(wav) { [weak self] result in
            TemporaryRecordings.delete(wav)
            switch result {
            case .success(let text):
                if text.isEmpty { self?.overlay.shakeEmpty() }
                self?.liveTyping.textArrived(text, of: wav) {
                    self?.send(.transcriptionSucceeded(text: text))
                }
            case .failure(TranscriptionError.interrupted):
                self?.liveTyping.forget(wav)
                // Not sent on: the restart or crash that caused this is an event of its own.
                self?.reportLostDictation()
            case .failure:
                self?.liveTyping.forget(wav)
                self?.dictationProblem = Text.recordingNotTranscribed()
                self?.send(.transcriptionFailed("sidecar error"))
            }
        }
    }

    // MARK: - Recording

    private func handle(_ event: HotkeyEvent) {
        switch hotkey.handle(event) {
        case .start: startRecording()
        case .finish: finishRecording()
        case .cancel: cancelRecording()
        case nil: break
        }
    }

    private func startRecording() {
        guard !isModelMissing, !isModelRepairable else {
            showModelWindow()
            return
        }
        guard Permission.microphone.isGranted else {
            report(Self.noMicrophoneAccess)
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Permission.microphone.request { [weak self] in self?.microphoneGranted() }
            } else {
                permissionsWindow.show()
            }
            return
        }
        send(.recordingStarted)
    }

    private var liveConditions: LiveConditions {
        LiveConditions(
            isTurnedOn: LiveTypingSetting.isOn, isModelFree: machine.state == .listening,
            hasAccess: Permission.accessibility.isGranted, isSecureInput: IsSecureEventInputEnabled(),
            isOwnAppActive: NSApp.isActive, isEarlierTextDone: false
        )
    }

    private func startRecorder() {
        dictationProblem = nil
        do {
            try recorder.start()
            liveTyping.recordingStarted()
        } catch {
            report(error.localizedDescription)
            // Handled after `overlay.show`, which it undoes.
            send(.recordingCancelled)
        }
    }

    private func finishRecording() {
        guard recorder.isRecording else { return }
        let live = liveTyping.recordingEnded()
        let samples = recorder.stop()
        let loudest = loudestWindowRMS(samples)
        Log.audio.notice("recorded \(Double(samples.count) / 16_000, format: .fixed(precision: 1)) s, loudest window RMS \(loudest)")
        guard !isSilentThroughout(samples) else {
            // Before the event that hides the overlay, which then waits for the shake.
            overlay.think()
            overlay.shakeEmpty()
            report(samples.isEmpty ? Text.silenceNoSound() : Text.silenceTooQuiet())
            send(.recordingCancelled)
            return
        }
        do {
            let wav = try TemporaryRecordings.write(samples)
            liveTyping.expectText(of: wav, for: live)
            send(.recordingFinished(wav: wav))
        } catch {
            Log.app.error("recording could not be written")
            report(Text.recordingNotWritten())
            send(.recordingCancelled)
        }
    }

    private func cancelRecording() {
        guard recorder.isRecording else { return }
        recorder.discard()
        _ = liveTyping.recordingEnded()
        send(.recordingCancelled)
    }

    // MARK: - Menu

    private func select(_ model: WhisperModel) {
        guard model.rawValue != transcriber.model else { return }
        WhisperModel.selected = model
        transcriber.model = model.rawValue
        // Another model was there after all; a download under way may go on.
        let isFirstStart = isModelMissing
        isModelMissing = false
        send(.userRestart)
        if isFirstStart {
            modelWindow.closeIfIdle()
            if !Permission.allGranted { permissionsWindow.show() }
        }
    }

    private func toggleLaunchAtLogin() {
        do {
            try LaunchAtLogin.toggle()
        } catch {
            Log.app.error("login item: \(error.localizedDescription, privacy: .public)")
            report(Text.launchAtLoginFailed())
        }
    }

    /// Speech that will never become text, because the sidecar crashed or was restarted.
    private func reportLostDictation() {
        report(Text.recordingLost())
    }

    private func report(_ problem: String) {
        dictationProblem = problem
        updateStatus()
    }

    private func updateStatus() {
        var state = machine.state
        var problems = [hotkeyProblem, dictationProblem]
        if let reason = transcriber.failureReason {
            if case .error = state { state = .error(reason) } else { problems.append(reason) }
        }
        statusItem.status = StatusItemController.Status(
            state: state, isRecording: machine.isRecording, isModelMissing: isModelMissing,
            isModelRepairable: isModelRepairable, problems: problems.compactMap { $0 }
        )
    }

    /// Keeps macOS from slowing the app down in the background while the user waits for text.
    private func updateActivity() {
        let isWorking = machine.isRecording || machine.state == .transcribing
        if isWorking, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Dictation"
            )
        } else if !isWorking, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
}
