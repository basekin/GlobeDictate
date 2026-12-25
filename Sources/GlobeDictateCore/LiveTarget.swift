/// Where text may be typed and corrected while the user speaks.
///
/// Anywhere else a letter may be a command and a backspace may delete something, so the text is
/// pasted at the end instead.
public enum LiveTarget: Equatable, Sendable {
    /// An editable text element that shows what is before its caret. Every deletion is checked there.
    case textField
    /// A terminal. What it shows is the screen, so nothing can be checked.
    case terminal
}

/// What is known about the place that receives the keys.
public struct TargetFacts: Equatable, Sendable {
    public struct Element: Equatable, Sendable {
        public var role: String
        public var isSecure = false
        /// False for a panel of another app, such as a launcher, above the app in front.
        public var belongsToFrontApp = true
        public var isWebContent = false
        public var isValueSettable = false
        public var isSelectionSettable = false
        /// nil if the element has no readable selection.
        public var selectedLength: Int?
        public var isTextReadable = false

        public init(role: String) { self.role = role }
    }

    public var bundleIdentifier: String?
    /// nil if the app reports no focused element.
    public var element: Element?

    public init(bundleIdentifier: String?, element: Element?) {
        self.bundleIdentifier = bundleIdentifier
        self.element = element
    }

    private static let textRoles: Set = ["AXTextField", "AXTextArea", "AXComboBox"]

    public var target: LiveTarget? {
        // Typing would replace the selection, and a wrong guess could not bring it back.
        if let length = element?.selectedLength, length > 0 { return nil }
        if element?.isSecure == true { return nil }
        if let terminal = Terminal.all[bundleIdentifier ?? ""], terminal.hasFocus(element) { return .terminal }
        guard let element, Self.textRoles.contains(element.role), element.isValueSettable,
              element.isSelectionSettable, element.selectedLength == 0, element.isTextReadable
        else { return nil }
        return .textField
    }
}

/// The known terminals, and how each reports that its terminal view has the focus.
enum Terminal: Sendable {
    /// As a text area. Anything else, or nothing, is a sidebar, a search field or the like.
    case textArea
    /// The terminal is a web page.
    case web
    /// Draws its window itself and reports no more than that.
    case unreported

    static let all: [String: Terminal] = [
        "com.apple.Terminal": .textArea,
        "com.googlecode.iterm2": .textArea,
        "com.mitchellh.ghostty": .textArea,
        "com.cmuxterm.app": .textArea,
        "dev.warp.Warp-Stable": .unreported,
        "net.kovidgoyal.kitty": .unreported,
        "org.alacritty": .unreported,
        "com.github.wez.wezterm": .unreported,
        "com.raphaelamorim.rio": .unreported,
        "co.zeit.hyper": .web,
        "org.tabby": .web,
    ]

    func hasFocus(_ element: TargetFacts.Element?) -> Bool {
        guard let element else { return self != .textArea }
        guard element.belongsToFrontApp else { return false }
        return switch self {
        case .textArea: element.role == "AXTextArea" && !element.isWebContent
        case .web: element.isWebContent && ["AXTextArea", "AXTextField", "AXWebArea"].contains(element.role)
        case .unreported: ["AXTextArea", "AXWindow", "AXUnknown"].contains(element.role) && !element.isWebContent
        }
    }
}

/// Everything besides the target that live typing depends on.
public struct LiveConditions: Equatable, Sendable {
    public var isTurnedOn: Bool
    /// The model is loaded and has no earlier recording to transcribe.
    public var isModelFree: Bool
    public var hasAccess: Bool
    public var isSecureInput: Bool
    public var isOwnAppActive: Bool
    /// The text of an earlier recording is completely in the app, and the clipboard given back.
    public var isEarlierTextDone: Bool
    /// The recording may still turn out to be a short press, which must leave nothing behind.
    public var isUndecided: Bool

    public init(
        isTurnedOn: Bool, isModelFree: Bool, hasAccess: Bool,
        isSecureInput: Bool, isOwnAppActive: Bool, isEarlierTextDone: Bool,
        isUndecided: Bool = false
    ) {
        self.isTurnedOn = isTurnedOn
        self.isModelFree = isModelFree
        self.hasAccess = hasAccess
        self.isSecureInput = isSecureInput
        self.isOwnAppActive = isOwnAppActive
        self.isEarlierTextDone = isEarlierTextDone
        self.isUndecided = isUndecided
    }

    /// Checked when a recording starts. If not, its text is pasted at the end.
    public var allowGuessing: Bool { isTurnedOn && isModelFree }
    /// Checked before the first word.
    public var allowTyping: Bool {
        hasAccess && !isSecureInput && !isOwnAppActive && isEarlierTextDone && !isUndecided
    }
}
