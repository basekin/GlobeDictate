import AppKit
import GlobeDictateCore

/// Asked when the user quits by hand while a text is waiting. Nothing else that ends the app may be held
/// up by it: then the text is handed over to the next run.
@MainActor
enum QuitQuestion {
    enum Answer {
        case copy, forget, stay
    }

    /// Whether the app may quit now. `ask` is replaced in tests.
    static func allowsQuitting(_ inserter: TextInserter, ask: @MainActor () -> Answer = ask) -> Bool {
        guard !inserter.waitingText.isEmpty else { return true }
        switch ask() {
        case .copy:
            return inserter.copyWaitingText()
        case .forget:
            inserter.discardWaitingText()
            return true
        case .stay:
            return false
        }
    }

    private static func ask() -> Answer {
        var focus = FocusLoan()
        focus.remember()
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = Text.waitingQuitTitle()
        alert.informativeText = Text.waitingQuitBody()
        alert.addButton(withTitle: Text.waitingQuitCopy())
        // Esc works only for a button that is called "Cancel" in English.
        alert.addButton(withTitle: Text.waitingQuitStay()).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: Text.waitingQuitForget())
        alert.window.level = .floating
        let response = alert.runModal()
        focus.giveBack()
        return switch response {
        case .alertFirstButtonReturn: .copy
        case .alertThirdButtonReturn: .forget
        default: .stay
        }
    }
}
