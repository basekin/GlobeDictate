import AppKit
import AVFoundation
import Carbon
import GlobeDictateCore

/// Connects the hotkey, recorder, sidecar and inserter through `AppStateMachine`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static var noMicrophoneAccess: String { Text.noMicrophoneAccess() }

    private let hotkeyMonitor = HotkeyMonitor(shortcut: ShortcutSetting.shortcut)
    private let recorder = AudioRecorder()
    private let transcriber = SidecarTranscriber(model: WhisperModel.selected.rawValue)
    private lazy var modelRest = ModelRestTimer(.init(
        isBusy: { [weak self] in self?.isDictating == true },
        rest: { [weak self] in self?.send(.restDue) }
    ))
    private let presence = UserPresence()
    private lazy var inserter: TextInserter = TextInserter(system: .init(
        isUserAway: { [presence] in MainActor.assumeIsolated { presence.isAway } },
        areHotkeyKeysUp: { [hotkeyMonitor] in hotkeyMonitor.areKeysUp },
        dictation: { [weak self] in MainActor.assumeIsolated { self?.liveTyping.phase ?? .none } },
        waitingShortcut: { [weak self] in MainActor.assumeIsolated { self?.waitingShortcut } },
        typing: { [hotkeyMonitor] in TypingSystem(hotkey: hotkeyMonitor.watch).typerSystem }
    ))
    /// Holds for as long as the text waits.
    private var waitingProblem: String?
    private let mask = LandMask.bundled()
    private lazy var statusItem = StatusItemController(mask: mask)
    private let permissionsWindow = PermissionsWindow()
    private lazy var shortcutWindow = ShortcutWindow(.init(
        shortcut: { [hotkeyMonitor] in hotkeyMonitor.shortcut },
        use: { [weak self] in try self?.use($0) },
        beginCapture: { [weak self] onCapture in
            // The shortcut could not end it any more.
            self?.endDictation()
            self?.hotkeyMonitor.beginCapture(onCapture)
        },
        endCapture: { [hotkeyMonitor] in hotkeyMonitor.endCapture() }
    ))
    private lazy var settingsWindow = SettingsWindow(.init(
        waitingTextShortcut: { [weak self] in self?.waitingShortcut },
        shortcut: { [hotkeyMonitor] in hotkeyMonitor.shortcut.name() }
    ))
    private let modelWindow = ModelWindow(downloader: ModelDownloader())
    /// Nothing works until the user has downloaded the model or chosen one that is there.
    private var isModelMissing = !WhisperModel.selected.isDownloaded
    private var overlay: OverlayPresenting = NoOverlay()

    private var hotkey = HotkeyStateMachine()
    /// While its actions are carried out, `hotkey` is ahead of the recorder.
    private var isPerforming = false
    private var machine = AppStateMachine()
    private var waitingEvents: [AppEvent] = []
    private var isHandlingEvents = false

    private lazy var liveTyping = LiveTyping(inserter: inserter, surroundings: .init(
        conditions: { [weak self] in self?.liveConditions },
        audio: { [recorder] in recorder.audio },
        makeTyper: { [hotkeyMonitor] in
            LiveTyper(system: TypingSystem(hotkey: hotkeyMonitor.watch).typerSystem)
        },
        guess: { [transcriber] in transcriber.guess($0, language: $1, completion: $2) },
        prepare: { [transcriber] in transcriber.prepare($0, from: $1, completion: $2) },
        frontApp: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    ))

    private lazy var trialListener = TrialListener(surroundings: .init(
        isAllowed: { [weak self] in self?.mayListenForPhrase ?? false },
        isReady: { [weak self] in self?.machine.isModelIdle ?? false },
        whenReady: { [weak self] in self?.wakeModel(then: $0) },
        // A guess, as a dictation that ends meanwhile makes the server give it up.
        transcribe: { [transcriber] wav, language, completion in
            transcriber.guess(wav, language: language) { completion($0.map(\.text)) }
        },
        overlay: { [weak self] in self?.overlay ?? NoOverlay() }
    ))
    /// Called once the model can be used.
    private var modelWaiters: [() -> Void] = []

    private let keeper = DictationKeeper()
    /// Of the recording under way; nil unless the user has switched keeping on by hand.
    private var journal: DictationJournal?

    private var hotkeyProblem: String?
    /// The last thing that went wrong with a dictation; cleared when the next one starts.
    private var dictationProblem: String?
    private var activity: (token: NSObjectProtocol, isRecording: Bool)?
    private var terminationSignal: DispatchSourceSignal?
    private let restartGate = RestartGate()
    private lazy var updater = SparkleUpdater(gate: restartGate)

    // MARK: - Life cycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = Look.selected.appearance
        TemporaryRecordings.deleteAll()
        keeper.cleanUp()
        dictationProblem = MessageAfterRestart.take()
        quitCleanlyOnTerminationSignal()
        connect()
        do {
            try hotkeyMonitor.start()
        } catch {
            hotkeyProblem = error.localizedDescription
        }
        inserter.takeOverWaitingText()
        if isModelMissing {
            showModelWindow()
        } else {
            startWithModel()
        }
        prepareRecorder()
        updateStatus()
        // Last, so that the hotkey and the model do not wait for the graphics.
        prepareOverlay()
        updater?.start()
    }

    /// The first steps that make sense only once there is a model.
    private func startWithModel() {
        modelRest.used()
        transcriber.start()
        if !Permission.allGranted { showPermissions() }
    }

    private func showPermissions() {
        permissionsWindow.shortcut = hotkeyMonitor.shortcut.name()
        permissionsWindow.show()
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Not `.terminateLater`, which would keep the dictation's timers from running.
        restartGate.allowsQuitting { NSApp.terminate(nil) } ? .terminateNow : .terminateCancel
    }

    /// Whether quitting now would lose something the user has said.
    private var isDictating: Bool {
        recorder.isRecording || hotkey.isActive || machine.isWorking || liveTyping.isActive || !inserter.isIdle
            || trialListener.isActive
    }

    func applicationWillTerminate(_ notification: Notification) {
        trialListener.cancel()
        recorder.discard()
        transcriber.stop()
        inserter.restoreNow()
        liveTyping.quit()
        if restartGate.isReleased { MessageAfterRestart.leave(dictationProblem) }
        TemporaryRecordings.deleteAll()
        keeper.finish()
        Log.app.notice("quit")
    }

    private func prepareOverlay() {
        guard let mask else { return }
        do {
            overlay = OverlayPanel(renderer: try GlobeRenderer(mask: mask))
            overlay.onStartup = { [weak self] phase in self?.statusItem.follow(phase) }
            overlay.landingSite = { [weak self] in self?.statusItem.landingSite }
            if !isModelMissing { overlay.playStartup() }
            // Taken over from the last run, before there was a globe.
            if !inserter.waitingText.isEmpty { overlay.tellWaiting(shortcut: waitingShortcut) }
        } catch {
            Log.app.error("no overlay: \(error, privacy: .public)")
        }
    }

    private func connect() {
        hotkeyMonitor.onEvent = { [weak self] event in self?.handle(event) }
        hotkeyMonitor.isTypingLive = { [weak self] time in
            guard let self else { return false }
            return liveTyping.isActive(time - hotkey.startedAt)
        }
        hotkeyMonitor.needsTicks = { [weak self] in self?.hotkey.isActive == true }
        hotkeyMonitor.onRegistrationChange = { [weak self] error in
            // Nothing else could end a hands-free recording.
            if error != nil { self?.endDictation() }
            self?.hotkeyProblem = error?.localizedDescription
            self?.updateStatus()
        }
        recorder.onFeatures = { [weak self] features in
            self?.overlay.update(features)
            self?.statusItem.update(features)
        }
        recorder.onLost = { [weak self] error in
            guard let self else { return }
            report(error.localizedDescription)
            // With the key held, the user lets go soon. Hands-free, minutes of speech would be missed.
            if hotkey.isHandsFree { endDictation() }
        }
        presence.onLeave = { [weak self] in
            // The microphone first, then the keys that may still be sent for earlier recordings.
            self?.endDictation()
            self?.liveTyping.halt()
        }
        transcriber.onReady = { [weak self] in self?.send(.modelReady) }
        transcriber.onCrash = { [weak self] in self?.send(.sidecarCrashed) }
        hotkeyMonitor.onExtraShortcut = { [weak self] extra in
            switch extra {
            case .typeWaitingText: self?.typeWaitingText()
            case .trialMode: self?.trialListener.press()
            }
        }
        inserter.onMissingPermission = { [weak self] in self?.showPermissions() }
        inserter.onWaiting = { [weak self] message in
            guard let self else { return }
            waitingProblem = message
            overlay.tellWaiting(shortcut: waitingShortcut)
            updateStatus()
        }
        inserter.waitingText.onChange = { [weak self] isWaiting in
            guard let self else { return }
            hotkeyMonitor.setEnabled(isWaiting, .typeWaitingText)
            if !isWaiting {
                waitingProblem = nil
                overlay.stopTelling()
            }
            updateStatus()
        }
        inserter.onProblem = { [weak self] problem in self?.report(problem) }
        permissionsWindow.onGranted = { [weak self] permission in
            switch permission {
            case .microphone: self?.microphoneGranted()
            case .accessibility: self?.hotkeyMonitor.checkAccess()
            }
        }
        modelWindow.onFinished = { [weak self] in self?.modelArrived() }
        statusItem.onDownloadModel = { [weak self] in self?.showModelWindow() }
        statusItem.onOpen = { [weak self] in self?.hotkeyMonitor.retryRegistration() }
        statusItem.onFinishDictation = { [weak self] in self?.endDictation() }
        statusItem.onOpenSettings = { [weak self] in self?.settingsWindow.show() }
        // The other settings are read when they are needed.
        settingsWindow.onChange = { [weak self] in
            NSApp.appearance = Look.selected.appearance
            self?.updateStatus()
        }
        settingsWindow.onChooseShortcut = { [weak self] in self?.shortcutWindow.show() }
        settingsWindow.onSelectModel = { [weak self] model in self?.select(model) }
        settingsWindow.onToggleLaunchAtLogin = { [weak self] in self?.toggleLaunchAtLogin() }
        settingsWindow.onCheckPermissions = { [weak self] in self?.showPermissions() }
        settingsWindow.updater = updater
        statusItem.onTypeWaitingText = { [weak self] in self?.typeWaitingText() }
        statusItem.onDiscardWaitingText = { [weak self] in self?.inserter.discardWaitingText() }
        statusItem.onQuit = { [weak self] in
            if let self, !QuitQuestion.allowsQuitting(inserter) { return }
            NSApp.terminate(nil)
        }
        statusItem.onRestart = { [weak self] in self?.send(.userRestart) }
        statusItem.updater = updater
        restartGate.isBusy = { [weak self] in
            guard let self else { return false }
            return isDictating || modelWindow.isDownloading
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil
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

    /// A hands-free recording must not go on when the Mac is opened again.
    @objc private func willSleep() {
        endDictation()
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
            if !machine.isRecording, !trialListener.isListening { overlay.think() }
            effects.forEach(run)
            if case .error = machine.state, recorder.isRecording {
                // Nothing will become of it, but a kept dictation needs its sound.
                if journal != nil { journal?.audio = recorder.stop(atOnce: true) } else { recorder.discard() }
                _ = liveTyping.recordingEnded()
                closeJournal("lost")
                reportLostDictation()
            }
        }
        isHandlingEvents = false
        if !recorder.isRecording, !isPerforming { hotkey.reset() }
        if machine.state == .ready { overlay.finishStartup() }
        if machine.state != previous {
            Log.app.notice("state: \(String(describing: self.machine.state), privacy: .public)")
        }
        if machine.state != previous, !machine.isWorking { keeper.dictationEnded() }
        modelRest.update(isIdle: machine.isModelIdle)
        updateActivity()
        updateStatus()
        if machine.isModelIdle {
            let waiters = modelWaiters
            modelWaiters = []
            waiters.forEach { $0() }
        }
    }

    /// Only while there is no dictation, which would bring the model back by itself.
    private func wakeModel(then step: @escaping () -> Void) {
        modelWaiters.append(step)
        if machine.isResting { send(.userRestart) }
    }

    private var mayListenForPhrase: Bool {
        machine.state == .ready && !isDictating && !isModelMissing && !presence.isAway
            && Permission.microphone.isGranted
    }

    private func run(_ effect: AppEffect) {
        switch effect {
        case .transcribe(let wav):
            modelRest.used()
            transcribe(wav)
        case .insert(let text): liveTyping.insert(text)
        case .restartSidecar: transcriber.start()
        case .stopSidecar:
            Log.app.notice("the model rests")
            transcriber.stop()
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
        perform(hotkey.handle(event))
    }

    private func perform(_ actions: [HotkeyAction]) {
        isPerforming = true
        for action in actions {
            switch action {
            case .start: startRecording()
            case .finish: finishRecording(isAttended: true)
            case .finishUnattended: finishRecording(isAttended: false)
            case .cancel: cancelRecording()
            case .goHandsFree: updateStatus()
            }
        }
        isPerforming = false
        // It could not start, or something else ended it: the next press is a first one.
        if !recorder.isRecording { hotkey.reset() }
    }

    /// Ends a recording that the shortcut would have to end. Its text is not pasted.
    private func endDictation() {
        trialListener.cancel()
        perform(hotkey.stop())
    }

    private func use(_ shortcut: Shortcut) throws {
        endDictation()
        try hotkeyMonitor.use(shortcut)
        ShortcutSetting.shortcut = shortcut
        hotkeyProblem = nil
        updateStatus()
    }

    private func startRecording() {
        trialListener.cancel()
        guard !presence.isAway else { return }
        guard !isModelMissing, !isModelRepairable else {
            showModelWindow()
            return
        }
        guard Permission.microphone.isGranted else {
            report(Self.noMicrophoneAccess)
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Permission.microphone.request { [weak self] in self?.microphoneGranted() }
            } else {
                showPermissions()
            }
            return
        }
        send(.recordingStarted)
    }

    private var liveConditions: LiveConditions {
        LiveConditions(
            isTurnedOn: LiveTypingSetting.isOn, isModelFree: machine.state == .listening,
            hasAccess: Permission.accessibility.isGranted, isSecureInput: IsSecureEventInputEnabled(),
            isOwnAppActive: NSApp.isActive, isEarlierTextDone: false,
            isUndecided: hotkey.isUndecided
        )
    }

    private func startRecorder() {
        dictationProblem = nil
        do {
            try recorder.start()
            journal = keeper.begin([
                "version": Bundle.main.object(forInfoDictionaryKey: "GlobeDictateFullVersion") as? String ?? "unknown",
                "model": transcriber.model, "live-typing": LiveTypingSetting.isOn,
            ])
            liveTyping.recordingStarted(journal: journal)
        } catch {
            report(error.localizedDescription)
            // Handled after `overlay.show`, which it undoes.
            send(.recordingCancelled)
        }
    }

    /// `isAttended`: the user ended it, so the text belongs where the focus is.
    private func finishRecording(isAttended: Bool) {
        guard recorder.isRecording else { return }
        let isAway = presence.isAway
        // Behind the lock screen nothing comes before switching off the microphone.
        let early = isAway ? recorder.stop(atOnce: true) : nil
        if isAway { liveTyping.halt() }
        let live = liveTyping.recordingEnded()
        let samples = early ?? recorder.stop()
        journal?.audio = samples
        journal?.add("released", ["by-user": isAttended, "length": Double(samples.count) / 16_000])
        let loudest = loudestWindowRMS(samples)
        Log.audio.notice("recorded \(Double(samples.count) / 16_000, format: .fixed(precision: 1)) s, loudest window RMS \(loudest)")
        guard !isSilentThroughout(samples) else {
            // Before the event that hides the overlay, which then waits for the shake.
            overlay.think()
            overlay.shakeEmpty()
            report(samples.isEmpty ? Text.silenceNoSound() : Text.silenceTooQuiet())
            closeJournal("silent")
            send(.recordingCancelled)
            return
        }
        do {
            let wav = try TemporaryRecordings.write(samples)
            liveTyping.expectText(of: wav, for: live, mayPaste: isAttended, journal: journal)
            journal = nil
            send(.recordingFinished(wav: wav))
        } catch {
            Log.app.error("recording could not be written")
            closeJournal("not-written")
            report(Text.recordingNotWritten())
            send(.recordingCancelled)
        }
    }

    private func cancelRecording() {
        guard recorder.isRecording else { return }
        recorder.discard()
        _ = liveTyping.recordingEnded()
        // A short press is no dictation.
        journal = nil
        send(.recordingCancelled)
    }

    private func closeJournal(_ result: String) {
        journal?.close(result)
        journal = nil
    }

    // MARK: - Menu

    private func select(_ model: WhisperModel) {
        guard model.rawValue != transcriber.model else { return }
        WhisperModel.selected = model
        transcriber.model = model.rawValue
        // Another model was there after all; a download under way may go on.
        let isFirstStart = isModelMissing
        isModelMissing = false
        modelRest.used()
        send(.userRestart)
        if isFirstStart {
            modelWindow.closeIfIdle()
            if !Permission.allGranted { showPermissions() }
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

    private func typeWaitingText() {
        // At once, not only when the whole text is there. If it goes on waiting, the hint comes back.
        overlay.stopTelling()
        inserter.typeWaitingText()
    }

    /// nil if its keys are those for dictation. By key, as the same keys can have another `character`.
    private var waitingShortcut: String? {
        let extra = ExtraShortcut.typeWaitingText.shortcut, own = hotkeyMonitor.shortcut
        return own.code == extra.code && own.modifiers == extra.modifiers ? nil : extra.name()
    }

    private func updateStatus() {
        var state = machine.state
        var problems = [dictationProblem, waitingProblem]
        if let reason = transcriber.failureReason {
            if case .error = state { state = .error(reason) } else { problems.append(reason) }
        }
        statusItem.status = StatusItemController.Status(
            state: state, isRecording: machine.isRecording, isHandsFree: hotkey.isHandsFree,
            shortcut: hotkeyMonitor.shortcut.name(), shortcutProblem: hotkeyProblem, isModelMissing: isModelMissing,
            isModelRepairable: isModelRepairable, waitingText: !inserter.waitingText.isEmpty,
            waitingTextShortcut: waitingShortcut, problems: problems.compactMap { $0 }
        )
    }

    /// Keeps macOS from slowing the app down in the background while the user waits for text, and the
    /// screen from being switched off and locked during a long hands-free recording.
    private func updateActivity() {
        let isRecording = machine.isRecording
        // Also while a finished recording waits for the model.
        let isWorking = machine.isWorking
        guard isWorking != (activity != nil) || isRecording != (activity?.isRecording ?? false) else { return }
        let old = activity?.token
        activity = nil
        if isWorking {
            var options: ProcessInfo.ActivityOptions = [.userInitiatedAllowingIdleSystemSleep, .latencyCritical]
            if isRecording { options.insert(.idleDisplaySleepDisabled) }
            activity = (ProcessInfo.processInfo.beginActivity(options: options, reason: "Dictation"), isRecording)
        }
        if let old { ProcessInfo.processInfo.endActivity(old) }
    }
}
