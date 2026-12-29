import AppKit
import GlobeDictateCore

/// Texts that could not be typed where they were dictated, until the user has them typed elsewhere.
/// In memory only: never on disk, in the log or on the user's clipboard. Main thread only.
final class WaitingText {
    /// After so long nobody remembers it, and it would come as a surprise.
    static let lifetime: TimeInterval = 60 * 60

    /// Whether there is a text now; called when that changes.
    var onChange: (Bool) -> Void = { _ in }

    private(set) var text = "" {
        didSet { if text.isEmpty != oldValue.isEmpty { onChange(!text.isEmpty) } }
    }
    var isEmpty: Bool { text.isEmpty }

    private let handover: Handover
    private let now: () -> Date
    private let later: (TimeInterval, @escaping () -> Void) -> Void
    private var end = Date.distantPast
    /// Changes with every new end, so that the timer of an older one does nothing.
    private var generation = 0

    /// The clock and the timer are replaced in tests. The timer goes on while the Mac sleeps.
    init(
        handover: Handover = Handover(), now: @escaping () -> Date = { .now },
        later: @escaping (TimeInterval, @escaping () -> Void) -> Void = {
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + $0, execute: $1)
        }
    ) {
        self.handover = handover
        self.now = now
        self.later = later
    }

    /// Texts that pile up are joined, so that none is lost. Cleaned as for typing, so that what was
    /// typed can be counted.
    func add(_ new: String) {
        let new = TypableText.clean(new)
        guard !new.isEmpty else { return }
        text = isEmpty ? new : text + " " + new
        keep(until: now() + Self.lifetime)
    }

    /// So many characters from its beginning are in an app now. Those added meanwhile stay.
    func didType(_ count: Int) {
        text = String(text.dropFirst(count).drop { $0 == " " })
    }

    func forget() { text = "" }

    /// The user is about to use it, so it must not vanish on the way.
    func keepLonger() { keep(until: max(end, now() + 60)) }

    private func keep(until end: Date) {
        self.end = end
        generation += 1
        let current = generation
        later(end.timeIntervalSince(now())) { [weak self] in
            guard let self, generation == current, !isEmpty else { return }
            Log.insert.notice("waiting text forgotten after a while")
            forget()
        }
    }

    // MARK: - From one run of the app to the next

    /// For quitting: the next run finds it, if it comes before the time is up.
    func handOver() {
        guard !isEmpty else { return }
        handover.leave(text, until: end)
        forget()
    }

    /// Takes what the last run has left. True if there was something.
    func takeOver() -> Bool {
        guard let left = handover.take(), left.end > now() else { return false }
        text = isEmpty ? left.text : left.text + " " + text
        keep(until: max(end, left.end))
        return true
    }

    /// A pasteboard of our own. It is held by the system's pasteboard server, so it outlives the app but
    /// not the user's session, and the user's clipboard has nothing to do with it.
    struct Handover {
        private static let end = NSPasteboard.PasteboardType("local.globedictate.end")

        /// Not shared with a build under another identifier.
        var name = NSPasteboard.Name((Bundle.main.bundleIdentifier ?? "globedictate-unpackaged") + ".waiting")

        func leave(_ text: String, until end: Date) {
            let pasteboard = NSPasteboard(name: name)
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            item.setString(String(end.timeIntervalSince1970), forType: Self.end)
            if !pasteboard.writeObjects([item]) { Log.insert.error("waiting text could not be handed over") }
        }

        /// Nothing is left there afterwards.
        func take() -> (text: String, end: Date)? {
            let pasteboard = NSPasteboard(name: name)
            defer { pasteboard.clearContents() }
            guard let text = pasteboard.string(forType: .string), !text.isEmpty,
                  let end = pasteboard.string(forType: Self.end).flatMap(Double.init)
            else { return nil }
            return (text, Date(timeIntervalSince1970: end))
        }
    }
}
