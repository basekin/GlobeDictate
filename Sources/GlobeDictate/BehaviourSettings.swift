import AppKit

/// Whether the windows and the menu are light or dark. The icon follows the menu bar all the same,
/// and the globe looks the same on everything.
enum Look: String, CaseIterable {
    /// As the Mac is, also when it changes in the evening.
    case system
    case light, dark

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static var selected: Look {
        get { UserDefaults.standard.string(forKey: "look").flatMap(Self.init) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "look") }
    }
}

/// What happens to a text that could not be completed where it was dictated.
enum UnfinishedText: String, CaseIterable {
    /// It waits inside the app, and a shortcut types it. The clipboard is left alone.
    case waits
    /// It replaces the clipboard, as up to v0.0.6.
    case clipboard

    static var selected: UnfinishedText {
        get { UserDefaults.standard.string(forKey: "unfinishedText").flatMap(Self.init) ?? .waits }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "unfinishedText") }
    }
}

/// When earlier mistakes in the live text are corrected.
enum CorrectionTime: String, CaseIterable {
    /// In the pauses, so that little is left for the end.
    case whileSpeaking
    /// All at once after the dictation, as up to v0.0.6.
    case atTheEnd

    static var selected: CorrectionTime {
        get { UserDefaults.standard.string(forKey: "correctionTime").flatMap(Self.init) ?? .whileSpeaking }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "correctionTime") }
    }
}

/// How long the speech model stays in memory without a dictation, in minutes.
enum ModelRest: Int, CaseIterable {
    case minutes15 = 15, minutes30 = 30, hour = 60, hours3 = 180
    case never = 0

    /// nil if it always stays.
    var seconds: TimeInterval? { self == .never ? nil : TimeInterval(rawValue) * 60 }

    static var selected: ModelRest {
        get { (UserDefaults.standard.object(forKey: "modelRestMinutes") as? Int).flatMap(Self.init) ?? .minutes30 }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "modelRestMinutes") }
    }
}
