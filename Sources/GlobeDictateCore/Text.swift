import Foundation

/// Every text the user can see. The interface is Turkish on a Turkish Mac and English everywhere
/// else: the English texts are here, so that they appear whatever is missing (a key, the language
/// folders, a bundle); the Turkish ones are in `Resources/tr.lproj/Localizable.strings`, which
/// `assemble_app.sh` copies into the app, next to a copy of the English ones in `en.lproj`.
/// Placeholders are `%@` (text) and `%d` (an error code, shown without separators); sizes
/// are formatted for the language before they get here.
public enum Text: String, CaseIterable, Sendable {
    // Status line and menu
    case stateListening = "state.listening"
    case stateModelMissing = "state.modelMissing"
    case stateLoading = "state.loading"
    case stateReady = "state.ready"
    case stateTranscribing = "state.transcribing"
    case stateError = "state.error"
    case menuRestart = "menu.restart"
    case menuDownloadModel = "menu.downloadModel"
    case menuRepairModel = "menu.repairModel"
    case settingsModel = "settings.model"
    case settingsModelNotDownloaded = "settings.model.notDownloaded"
    case settingsLiveTyping = "settings.liveTyping"
    case settingsLaunchAtLogin = "settings.launchAtLogin"
    case settingsCheckPermissions = "settings.permissions.check"
    case menuQuit = "menu.quit"

    // Permissions window
    case permissionsTitle = "permissions.title"
    case permissionsIntro = "permissions.intro"
    case permissionsMicrophone = "permissions.microphone"
    case permissionsMicrophoneWhy = "permissions.microphone.why"
    case permissionsAccessibility = "permissions.accessibility"
    case permissionsAccessibilityWhy = "permissions.accessibility.why"
    case permissionsGranted = "permissions.granted"
    case permissionsGrant = "permissions.grant"

    // Model window
    case modelCancel = "model.cancel"
    case modelFirstHeading = "model.first.heading"
    case modelFirstBody = "model.first.body"
    case modelRepairHeading = "model.repair.heading"
    case modelRepairBody = "model.repair.body"
    case modelPartial = "model.partial"
    case modelDownloading = "model.downloading"
    case modelChecking = "model.checking"
    case modelResume = "model.resume"
    case modelRepair = "model.repair"
    case modelDownload = "model.download"
    case modelRetry = "model.retry"
    case problemNoConnection = "problem.noConnection"
    case problemServer = "problem.server"
    case problemNotOurFile = "problem.notOurFile"
    case problemDamaged = "problem.damaged"
    case problemNoSpace = "problem.noSpace"
    case problemNotWritable = "problem.notWritable"

    // "Move to Applications" alert
    case launchTitle = "launch.title"
    case launchDiskImage = "launch.diskImage"
    case launchTemporary = "launch.temporary"
    case launchThen = "launch.then"

    // Messages in the menu
    case clipboardPaste = "message.clipboardPaste"
    case clipboardPasteFailed = "message.clipboardPasteFailed"
    case clipboardLost = "message.clipboardLost"
    case typingInterrupted = "message.typingInterrupted"
    case noAccessibility = "message.noAccessibility"
    case noMicrophoneAccess = "message.noMicrophoneAccess"
    case silenceNoSound = "message.noSound"
    case silenceTooQuiet = "message.tooQuiet"
    case recordingNotWritten = "message.recordingNotWritten"
    case recordingNotTranscribed = "message.recordingNotTranscribed"
    case recordingLost = "message.recordingLost"
    case launchAtLoginFailed = "message.launchAtLoginFailed"
    case hotkeyInUse = "hotkey.inUse"
    case hotkeyFailed = "hotkey.failed"
    case microphoneMissing = "microphone.missing"
    case microphoneFailed = "microphone.failed"

    // The transcription process
    case sidecarExited = "sidecar.exited"
    case sidecarLoadTimeout = "sidecar.loadTimeout"
    case sidecarStartFailed = "sidecar.startFailed"
    case sidecarNoReply = "sidecar.noReply"
    case sidecarFileMissing = "sidecar.fileMissing"
    case sidecarLoadFailed = "sidecar.loadFailed"
    case sidecarClosed = "sidecar.closed"
    case runtimeIncomplete = "runtime.incomplete"
    case runtimeNoPython = "runtime.noPython"

    // The shortcut and its window
    case stateHandsFree = "state.handsFree"
    case settingsShortcut = "settings.shortcut"
    case hotkeyNoAccess = "hotkey.noAccess"
    case keySpace = "key.space"
    case shortcutTitle = "shortcut.title"
    case shortcutHold = "shortcut.hold"
    case shortcutDouble = "shortcut.double"
    case shortcutChange = "shortcut.change"
    case shortcutCancel = "shortcut.cancel"
    case shortcutReset = "shortcut.reset"
    case shortcutPress = "shortcut.press"
    case shortcutPressHint = "shortcut.pressHint"
    case shortcutNotAllowed = "shortcut.notAllowed"
    case shortcutIsCommand = "shortcut.isCommand"
    case menuFinishDictation = "menu.finishDictation"
    case menuSupport = "menu.support"
    case menuSupportWhy = "menu.support.why"

    // Updates; Sparkle's windows have their own texts
    case menuUpdateAvailable = "menu.updateAvailable"
    case menuCheckForUpdates = "menu.checkForUpdates"
    case settingsCheckAutomatically = "settings.checkAutomatically"
    case updateChecking = "update.checking"
    case updateWaiting = "update.waiting"
    case updateFailedTitle = "update.failed.title"
    case updateFailedBody = "update.failed.body"

    // The settings window and the waiting text
    case menuSettings = "menu.settings"
    case menuTypeWaitingText = "menu.typeWaitingText"
    case menuTypeWaitingTextPlain = "menu.typeWaitingText.plain"
    case menuDiscardWaitingText = "menu.discardWaitingText"
    case settingsTitle = "settings.title"
    case settingsGeneral = "settings.general"
    case settingsLook = "settings.look"
    case settingsLookSystem = "settings.look.system"
    case settingsLookLight = "settings.look.light"
    case settingsLookDark = "settings.look.dark"
    case settingsExplanation = "settings.explanation"
    case settingsDictation = "settings.dictation"
    case settingsPermissions = "settings.permissions"
    case settingsPermissionsMissing = "settings.permissions.missing"
    case settingsLiveTypingWhy = "settings.liveTyping.why"
    case settingsUnfinished = "settings.unfinished"
    case settingsUnfinishedWhy = "settings.unfinished.why"
    case settingsUnfinishedWhyMenu = "settings.unfinished.why.menu"
    case settingsUnfinishedWaits = "settings.unfinished.waits"
    case settingsUnfinishedClipboard = "settings.unfinished.clipboard"
    case settingsCorrections = "settings.corrections"
    case settingsCorrectionsWhy = "settings.corrections.why"
    case settingsCorrectionsSpeaking = "settings.corrections.speaking"
    case settingsCorrectionsEnd = "settings.corrections.end"
    case settingsRest = "settings.rest"
    case settingsRestWhy = "settings.rest.why"
    case settingsRest15 = "settings.rest.minutes15"
    case settingsRest30 = "settings.rest.minutes30"
    case settingsRestHour = "settings.rest.hour"
    case settingsRestHours3 = "settings.rest.hours3"
    case settingsRestNever = "settings.rest.never"
    // A text that waits inside the app
    case waitingHint = "waiting.hint"
    case waitingHintMenu = "waiting.hint.menu"
    case waitingType = "waiting.type"
    case waitingInterrupted = "waiting.interrupted"
    case waitingRest = "waiting.rest"
    case waitingPasteFailed = "waiting.pasteFailed"
    case waitingNoAccess = "waiting.noAccess"
    case waitingPassword = "waiting.password"
    case waitingShortcut = "waiting.shortcut"
    case waitingMenu = "waiting.menu"
    case waitingQuitTitle = "waiting.quit.title"
    case waitingQuitBody = "waiting.quit.body"
    case waitingQuitCopy = "waiting.quit.copy"
    case waitingQuitStay = "waiting.quit.stay"
    case waitingQuitForget = "waiting.quit.forget"
    // Trial mode: the one question
    case trialTitle = "trial.title"
    case trialBody = "trial.body"
    case trialAgree = "trial.agree"
    case trialCancel = "trial.cancel"

    public var english: String {
        switch self {
        case .stateListening: "Listening…"
        case .stateModelMissing: "Speech model not downloaded yet"
        case .stateLoading: "Getting ready…"
        case .stateReady: "Ready (hold %@ and speak)"
        case .stateTranscribing: "Transcribing…"
        case .stateError: "Error: %@"
        case .menuRestart: "Restart"
        case .menuDownloadModel: "Download model…"
        case .menuRepairModel: "Repair model files…"
        case .settingsModel: "Model"
        case .settingsModelNotDownloaded: "%@ (not downloaded)"
        case .settingsLiveTyping: "Type while speaking"
        case .settingsLaunchAtLogin: "Launch at login"
        case .settingsCheckPermissions: "Check permissions"
        case .menuQuit: "Quit"
        case .menuSupport: "☕ Buy me a coffee ($5)…"
        case .menuSupportWhy: "Globe Dictate is free, without ads or tracking. A coffee helps pay for the next version."

        case .menuUpdateAvailable: "Update available: %@…"
        case .menuCheckForUpdates: "Check for updates…"
        case .settingsCheckAutomatically: "Check for updates automatically"
        case .updateChecking: "Checking for updates…"
        case .updateWaiting: "The update waits for the dictation or download to end"
        case .updateFailedTitle: "This copy of the app cannot update itself"
        case .updateFailedBody:
            "Download the newest version from github.com/basekin/GlobeDictate/releases and put it in the place of this one."

        case .permissionsTitle: "Globe Dictate Permissions"
        case .permissionsIntro:
            "Globe Dictate turns what you say while %@ is held into text. It needs two permissions:"
        case .permissionsMicrophone: "Microphone"
        case .permissionsMicrophoneWhy: "To record your speech while you dictate. Audio never leaves this Mac."
        case .permissionsAccessibility: "Accessibility"
        case .permissionsAccessibilityWhy:
            "To notice a shortcut with fn and to type text where the cursor is. Without it, such a shortcut does nothing, and text cannot be typed."
        case .permissionsGranted: "Allowed"
        case .permissionsGrant: "Allow…"

        case .modelCancel: "Cancel"
        case .modelFirstHeading: "The speech model has to be downloaded once"
        case .modelFirstBody:
            """
            Globe Dictate turns your speech into text with the Whisper large-v3-turbo model, which runs on \
            this Mac. The model takes up %@ and is downloaded from huggingface.co.

            The internet is used only for this download and to look for new versions. Your voice and your text never leave this Mac.
            """
        case .modelRepairHeading: "The speech model could not be opened"
        case .modelRepairBody:
            """
            The model files are checked; damaged or missing ones are downloaded again from huggingface.co \
            (at most %@). Intact files are not downloaded again.

            Damaged files are not deleted: "damaged" is added to their names and they stay beside the new ones.
            """
        case .modelPartial: "%@ downloaded; it continues where it left off."
        case .modelDownloading: "Downloading: %@"
        case .modelChecking: "Checking files…"
        case .modelResume: "Resume"
        case .modelRepair: "Check and repair"
        case .modelDownload: "Download model"
        case .modelRetry: "Try again"
        case .problemNoConnection:
            "Could not connect, or the connection was lost. The part already downloaded is kept; trying again continues where it left off."
        case .problemServer: "The server did not provide the file (code %d). Try again in a little while."
        case .problemNotOurFile:
            "Something other than the model came back. If your network shows a sign-in page, sign in there first."
        case .problemDamaged: "The downloaded file was damaged and has been deleted. Try again."
        case .problemNoSpace: "Not enough disk space. Free up at least %@ more and try again."
        case .problemNotWritable:
            "The model could not be written to disk. Check the write permission of the .cache folder in your home folder."

        case .launchTitle: "Move the app to the Applications folder first"
        case .launchDiskImage:
            "Globe Dictate was opened from inside the disk image (DMG) you downloaded. Drag GlobeDictate to the Applications folder in that window."
        case .launchTemporary:
            "macOS runs apps that have not been moved from a temporary location. Drag GlobeDictate to the Applications folder in Finder."
        case .launchThen:
            "Then open the app from there. Otherwise the permissions you give will not stick."

        case .clipboardPaste: "Text is on the clipboard; paste it with ⌘V"
        case .clipboardPasteFailed: "The text could not be pasted; it is on the clipboard, paste it with ⌘V"
        case .clipboardLost: "The last text could not be written to the clipboard and was lost"
        case .typingInterrupted: "Typing was interrupted; the whole text is on the clipboard, paste it with ⌘V"
        case .noAccessibility: "No Accessibility permission; the text is on the clipboard, paste it with ⌘V"
        case .noMicrophoneAccess: "No microphone permission"
        case .silenceNoSound: "No sound came from the microphone"
        case .silenceTooQuiet: "No sound detected (the microphone may be too quiet)"
        case .recordingNotWritten: "The recording could not be written to disk"
        case .recordingNotTranscribed: "The last recording could not be transcribed"
        case .recordingLost: "The last recording was lost: transcription was interrupted"
        case .launchAtLoginFailed: "Could not change launch at login"
        case .hotkeyInUse: "Another app is using the %@ shortcut"
        case .hotkeyFailed: "The %@ shortcut could not be registered (%d)"
        case .microphoneMissing: "No microphone found"
        case .microphoneFailed: "The microphone could not be started"

        case .sidecarExited: "The transcription process stopped (code %d)"
        case .sidecarLoadTimeout: "The model did not load in time"
        case .sidecarStartFailed: "The transcription process could not be started"
        case .sidecarNoReply: "The transcription process did not respond"
        case .sidecarFileMissing: "%@ was not found in the app"
        case .sidecarLoadFailed: "The model could not be loaded: %@"
        case .sidecarClosed: "The transcription process closed unexpectedly"
        case .runtimeIncomplete: "The app is incomplete; download and install GlobeDictate again"
        case .runtimeNoPython: "No Python environment; run scripts/install_sidecar.sh"

        case .stateHandsFree: "Listening… (press %@ to finish)"
        case .settingsShortcut: "Shortcut"
        case .hotkeyNoAccess: "%@ does not work without the Accessibility permission"
        case .keySpace: "Space"
        case .shortcutTitle: "Globe Dictate Shortcut"
        case .shortcutHold: "Hold it, speak, and let go."
        case .shortcutDouble: "Hands-free: press the key twice quickly and speak; press once more to finish."
        case .shortcutChange: "Change…"
        case .shortcutCancel: "Cancel"
        case .shortcutReset: "Reset to default"
        case .shortcutPress: "Press the new shortcut"
        case .shortcutPressHint: "A key together with fn, ⌃ or ⌥, or a function key alone. Esc leaves it as it is."
        case .menuFinishDictation: "Finish dictation"
        case .shortcutIsCommand: "%@ would block a command in other apps. Add fn, ⌃ or ⌥."
        case .shortcutNotAllowed: "%@ alone would get in the way of typing. Add fn, ⌃ or ⌥."

        case .menuSettings: "Settings…"
        case .menuTypeWaitingText: "Type the waiting text (%@)"
        case .menuTypeWaitingTextPlain: "Type the waiting text"
        case .menuDiscardWaitingText: "Discard the waiting text"
        case .settingsTitle: "Globe Dictate Settings"
        case .settingsGeneral: "General"
        case .settingsLook: "Appearance"
        case .settingsLookSystem: "System"
        case .settingsLookLight: "Light"
        case .settingsLookDark: "Dark"
        case .settingsExplanation: "Explanation"
        case .settingsDictation: "Dictation"
        case .settingsPermissions: "Permissions"
        case .settingsPermissionsMissing: "Missing: %@"
        case .settingsLiveTypingWhy: "Without it, the text is pasted all at once when the dictation ends."
        case .settingsUnfinished: "Unfinished text"
        case .settingsUnfinishedWhy:
            "A text that cannot be completed where you dictated it either waits until you press %@ and leaves the clipboard alone, or replaces what you copied."
        case .settingsUnfinishedWhyMenu:
            "A text that cannot be completed where you dictated it either waits until you type it from the menu and leaves the clipboard alone, or replaces what you copied."
        case .settingsUnfinishedWaits: "Keep it in the app"
        case .settingsUnfinishedClipboard: "Put it on the clipboard"
        case .settingsCorrections: "Corrections"
        case .settingsCorrectionsWhy: "Misheard words are corrected whenever you pause, or all at once at the end."
        case .settingsCorrectionsSpeaking: "While speaking, in the pauses"
        case .settingsCorrectionsEnd: "When the dictation ends"
        case .settingsRest: "Free the memory"
        case .settingsRestWhy:
            "When you have not dictated for this long, about 1.7 GB is freed; the first dictation afterwards starts typing a little later."
        case .settingsRest15: "After 15 minutes"
        case .settingsRest30: "After 30 minutes"
        case .settingsRestHour: "After 1 hour"
        case .settingsRestHours3: "After 3 hours"
        case .settingsRestNever: "Never"
        case .waitingHint: "Text is waiting"
        case .waitingHintMenu: "Text is waiting · see the menu"
        case .waitingType: "Text is waiting."
        case .waitingInterrupted: "Typing was interrupted; the whole text is waiting."
        case .waitingRest: "Typing was interrupted; the rest of the text is waiting."
        case .waitingPasteFailed: "The text could not be pasted and is waiting."
        case .waitingNoAccess: "No Accessibility permission; the text is waiting for it."
        case .waitingPassword: "Nothing is typed into password fields; the text is still waiting."
        case .waitingShortcut: "Type it with %@."
        case .waitingMenu: "Type it from the menu."
        case .waitingQuitTitle: "A text is still waiting"
        case .waitingQuitBody: "It has not been typed anywhere yet. If you copy it, it replaces what is on the clipboard now."
        case .waitingQuitCopy: "Copy Text and Quit"
        case .waitingQuitStay: "Don’t Quit"
        case .waitingQuitForget: "Quit Without It"
        case .trialTitle: "Keep your dictations on this Mac?"
        case .trialBody:
            "In trial mode, the sound and text of every dictation are kept, for 7 days and up to 500 MB. They never leave this Mac. To switch it off, say “Close sesame” the same way."
        case .trialAgree: "Keep"
        case .trialCancel: "Cancel"
        }
    }

    /// The text in the Mac's language. `arguments` fill the placeholders.
    public func callAsFunction(_ arguments: CVarArg..., in bundle: Bundle? = nil) -> String {
        let bundle = bundle ?? Localization.bundle
        return render(arguments, language: Localization.language(of: bundle), bundle: bundle)
    }

    /// The text in `language`, "en" or "tr", from the folders of `bundle`; English if it is not there.
    public func render(_ arguments: [CVarArg], language: String, bundle: Bundle? = nil) -> String {
        let bundle = bundle ?? Localization.bundle
        let format = Localization.table(language, in: bundle)?[rawValue] ?? english
        guard !arguments.isEmpty else { return format }
        return String(format: format, arguments: arguments)
    }
}

public enum Localization {
    /// The bundle with `en.lproj` and `tr.lproj`; the app itself. Replaced in tests.
    @TaskLocal public static var bundle = Bundle.main

    /// Makes every text appear in this language, "en" or "tr", inside `withValue`; tests only.
    @TaskLocal public static var languageOverride: String?

    /// "tr" if the bundle has Turkish texts and the Mac (or the app's own language setting) asks for
    /// Turkish; "en" in every other case.
    public static func language(of bundle: Bundle? = nil) -> String {
        let bundle = bundle ?? Localization.bundle
        if let languageOverride { return languageOverride }
        guard bundle.localizations.contains("tr"), bundle.preferredLocalizations.first == "tr" else { return "en" }
        return "tr"
    }

    public static func locale(of bundle: Bundle? = nil) -> Locale {
        Locale(identifier: language(of: bundle))
    }

    /// The texts of one language, nil if the bundle has none.
    static func table(_ language: String, in bundle: Bundle) -> [String: String]? {
        guard let path = bundle.path(
            forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language
        ) else { return nil }
        return NSDictionary(contentsOfFile: path) as? [String: String]
    }
}
