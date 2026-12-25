import Foundation
import GlobeDictateCore

/// The user's shortcut. Nothing is stored for the default.
enum ShortcutSetting {
    private static let defaultsKey = "shortcut"

    static var shortcut: Shortcut {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(Shortcut.init(stored:)) ?? .standard }
        set {
            if newValue == .standard {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            } else {
                UserDefaults.standard.set(newValue.stored, forKey: defaultsKey)
            }
        }
    }
}
