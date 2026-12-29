import AppKit
import GlobeDictateCore

/// The one switch for everything that is only for trying things out. Every such feature asks `isOn`
/// and has no setting of its own. For now that is keeping the dictations, so the switch is stored
/// as `KeepRecordings`, and `defaults write` works as well.
struct TrialMode {
    private static let agreement = "TrialModeAgreed" as CFString

    /// The user's own preferences of this app; replaced in tests.
    struct Store {
        var read: (CFString) -> CFTypeRef? = { key in
            Bundle.main.bundleIdentifier.flatMap { KeepRecordingsSetting.usersOwn(key, $0 as CFString) }
        }
        /// nil removes the value.
        var write: (CFString, CFTypeRef?) -> Void = { key, value in
            guard let app = Bundle.main.bundleIdentifier as CFString? else { return }
            CFPreferencesSetValue(key, value, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesAppSynchronize(app)
        }
    }

    var store = Store()
    /// Tells what will be kept, and passes on whether the user agrees. On main, maybe much later.
    var ask: (@escaping (Bool) -> Void) -> Void = TrialQuestion.ask

    var isOn: Bool { KeepRecordingsSetting.isOn(store.read(KeepRecordingsSetting.key)) }

    /// The user has never agreed to what is kept. Not asked if it is on already, by hand.
    var needsAgreement: Bool { !isOn && !hasAgreed }

    private var hasAgreed: Bool { KeepRecordingsSetting.isOn(store.read(Self.agreement)) }

    func agree() { store.write(Self.agreement, kCFBooleanTrue) }

    /// Whether it is on now. Does nothing without the agreement.
    func turnOn() -> Bool {
        if !needsAgreement { store.write(KeepRecordingsSetting.key, kCFBooleanTrue) }
        return isOn
    }

    /// Whether it is off now.
    func turnOff() -> Bool {
        store.write(KeepRecordingsSetting.key, nil)
        return !isOn
    }
}

/// Asked once, before the trial mode is switched on for the first time.
enum TrialQuestion {
    static func ask(_ completion: @escaping (Bool) -> Void) {
        // Not on the main queue: it would stand still until the answer, and with it any dictation.
        RunLoop.main.perform(inModes: [.common]) {
            completion(MainActor.assumeIsolated(run))
        }
    }

    @MainActor
    private static func run() -> Bool {
        var focus = FocusLoan()
        focus.remember()
        NSApp.activate()
        let alert = makeAlert()
        alert.window.level = .floating
        let isAgreed = alert.runModal() == .alertFirstButtonReturn
        focus.giveBack()
        return isAgreed
    }

    @MainActor
    static func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = Text.trialTitle()
        alert.informativeText = Text.trialBody()
        alert.addButton(withTitle: Text.trialAgree())
        alert.addButton(withTitle: Text.trialCancel()).keyEquivalent = "\u{1b}"
        return alert
    }
}
