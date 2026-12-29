import AppKit
import GlobeDictateCore
import os

/// Types a waiting text once, at the caret, with all the checks of `LiveTyper`, and knows how much of it
/// has been sent. Main thread only.
final class WaitingTextTyper {
    enum Outcome: Equatable {
        case typed
        /// The user did something else. So many characters are in the app.
        case stopped(after: Int)
        /// All or a part was sent, but the app shows something else.
        case doubtful
        /// Letters cannot be typed here; the text can be pasted.
        case notHere
        case password
    }

    private let text: String
    private let system: LiveTyper.System
    private let isPasswordField: (Focus) -> Bool
    private let sent = SentKeys()
    private let typer: LiveTyper

    /// `text` as from `TypableText.clean`.
    init(
        _ text: String, system: LiveTyper.System,
        isPasswordField: @escaping (Focus) -> Bool = WaitingTextTyper.isPasswordField
    ) {
        self.text = text
        self.isPasswordField = isPasswordField
        var system = system
        let post = system.post
        system.post = { [sent] key in sent.send(key, with: post) }
        self.system = system
        typer = LiveTyper(system: system)
    }

    /// `completion` is called on the main thread, after which nothing is typed.
    func start(completion: @escaping (Outcome) -> Void) {
        // In no time: all letters one after another, as fast as the app takes them.
        typer.update(to: text, within: 0)
        typer.finish(with: text) { [self] result in
            switch (result, typer.stopReason) {
            case (.completed, _): completion(.typed)
            case (.neverStarted, nil): lookForPassword { completion($0 ? .password : .notHere) }
            // Nothing is pasted either: the user went on to something else.
            case (.neverStarted, _): completion(.stopped(after: 0))
            // The app made something else of the letters, so it is not known what is there. Rather
            // twice than lost.
            case (.interrupted, .textChanged), (.interrupted, .screenDiffers), (.interrupted, .nothingOnScreen):
                completion(.doubtful)
            case (.interrupted, _):
                let count = sent.count
                completion(count >= text.count ? .typed : .stopped(after: count))
            }
        }
    }

    /// Not one more key; the completion follows.
    func halt() { typer.halt() }

    /// The same for quitting: how many characters have been sent. Not one more follows, for certain.
    func end() -> Int {
        typer.halt()
        return min(sent.close(), text.count)
    }

    private func lookForPassword(_ completion: @escaping (Bool) -> Void) {
        LiveTyper.queue.async { [self] in
            let isPassword = !system.mayType() || system.focus().map(isPasswordField) ?? false
            DispatchQueue.main.async { completion(isPassword) }
        }
    }

    /// Most password fields hide the keyboard from us as well, which `mayType` tells.
    private static func isPasswordField(_ focus: Focus) -> Bool {
        guard let element = focus.element else { return false }
        AXUIElementSetMessagingTimeout(element, 0.05)
        var subrole: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success
            && subrole as? String == kAXSecureTextFieldSubrole
    }
}

/// Counts the characters on their way into the app. Used on the typing queue and the main thread.
private final class SentKeys: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (count: 0, isClosed: false))

    var count: Int { state.withLock { $0.count } }

    func send(_ key: TypedKey, with post: (TypedKey) -> Bool) -> Bool {
        state.withLockUnchecked { state in
            guard !state.isClosed, post(key) else { return false }
            switch key {
            case .text(let text): state.count += text.count
            case .backspace: state.count -= 1
            }
            return true
        }
    }

    func close() -> Int {
        state.withLock {
            $0.isClosed = true
            return $0.count
        }
    }
}
