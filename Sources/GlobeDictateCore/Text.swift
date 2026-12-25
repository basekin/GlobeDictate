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
    case menuModel = "menu.model"
    case menuModelNotDownloaded = "menu.modelNotDownloaded"
    case menuLiveTyping = "menu.liveTyping"
    case menuLaunchAtLogin = "menu.launchAtLogin"
    case menuCheckPermissions = "menu.checkPermissions"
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
    case sidecarScriptMissing = "sidecar.scriptMissing"
    case sidecarLoadFailed = "sidecar.loadFailed"
    case sidecarClosed = "sidecar.closed"
    case runtimeIncomplete = "runtime.incomplete"
    case runtimeNoPython = "runtime.noPython"

    // The shortcut and its window
    case stateHandsFree = "state.handsFree"
    case menuShortcut = "menu.shortcut"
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
    case menuCheckAutomatically = "menu.checkAutomatically"
    case updateChecking = "update.checking"
    case updateWaiting = "update.waiting"
    case updateFailedTitle = "update.failed.title"
    case updateFailedBody = "update.failed.body"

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
        case .menuModel: "Model"
        case .menuModelNotDownloaded: "%@ (not downloaded)"
        case .menuLiveTyping: "Type while speaking"
        case .menuLaunchAtLogin: "Launch at login"
        case .menuCheckPermissions: "Check permissions"
        case .menuQuit: "Quit"
        case .menuSupport: "☕ Buy me a coffee ($5)…"
        case .menuSupportWhy: "Globe Dictate is free, without ads or tracking. A coffee helps pay for the next version."

        case .menuUpdateAvailable: "Update available: %@…"
        case .menuCheckForUpdates: "Check for updates…"
        case .menuCheckAutomatically: "Check for updates automatically"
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
            "To notice a shortcut with fn and to type text where the cursor is. Without it, such a shortcut does nothing, and text is left on the clipboard."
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
        case .sidecarScriptMissing: "whisper_server.py was not found in the app"
        case .sidecarLoadFailed: "The model could not be loaded: %@"
        case .sidecarClosed: "The transcription process closed unexpectedly"
        case .runtimeIncomplete: "The app is incomplete; download and install GlobeDictate again"
        case .runtimeNoPython: "No Python environment; run scripts/install_sidecar.sh"

        case .stateHandsFree: "Listening… (press %@ to finish)"
        case .menuShortcut: "Shortcut…"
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
