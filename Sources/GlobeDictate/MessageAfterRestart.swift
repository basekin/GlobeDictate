import Foundation

/// What the menu had to tell when the app restarted into a new version, for example that a text is
/// on the clipboard. Shown once by the new version. Never holds the text itself.
enum MessageAfterRestart {
    private static let key = "messageAfterRestart"

    static func leave(_ message: String?, in defaults: UserDefaults = .standard) {
        if let message { defaults.set(message, forKey: key) }
    }

    static func take(from defaults: UserDefaults = .standard) -> String? {
        defer { defaults.removeObject(forKey: key) }
        return defaults.string(forKey: key)
    }
}
