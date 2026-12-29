import Foundation

/// Whether the dictations are kept on this Mac, for examining failures. Off, and no menu or setting
/// switches it on: only `TrialMode`, after the user has agreed, or the user by hand, for the next
/// dictation on: `defaults write local.globedictate KeepRecordings -bool true`
enum KeepRecordingsSetting {
    static let key = "KeepRecordings" as CFString

    /// Only the user's own setting for this very app counts: no arguments, no defaults that code
    /// registers, no settings for all apps. Those could come from elsewhere than the user's hand.
    /// `read` is replaced in tests.
    static func isOn(
        for app: String? = Bundle.main.bundleIdentifier,
        read: (_ key: CFString, _ app: CFString) -> CFTypeRef? = usersOwn
    ) -> Bool {
        guard let app else { return false }
        return isOn(read(key, app as CFString))
    }

    static func usersOwn(_ key: CFString, _ app: CFString) -> CFTypeRef? {
        CFPreferencesAppSynchronize(app)
        return CFPreferencesCopyValue(key, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    /// A real boolean, not a text or number that looks like one.
    static func isOn(_ value: CFTypeRef?) -> Bool {
        guard let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value as? Bool == true
    }
}
