import Foundation
import os

/// What happened in one dictation, for `KeptDictations`. Collected in memory and written after it, so
/// that nothing waits. Holds what the user said and what the app typed, never what else is on the
/// screen or in a field. May be used on any thread.
final class DictationJournal: @unchecked Sendable {
    let date: Date

    private struct Event {
        var time: TimeInterval
        var name: String
        var fields: [String: Any]
    }

    private struct State {
        var events: [Event] = []
        var audio: [Float]?
        var isClosed = false
    }

    private let start = ProcessInfo.processInfo.systemUptime
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let onClose: (DictationJournal) -> Void

    init(date: Date, details: [String: Any], onClose: @escaping (DictationJournal) -> Void = { _ in }) {
        self.date = date
        self.onClose = onClose
        let details = details.merging(["date": date.ISO8601Format(.iso8601(timeZone: .current))]) { $1 }
        state.withLockUnchecked { $0.events.append(Event(time: 0, name: "start", fields: details)) }
    }

    /// All of the recording, as the final transcription gets it.
    var audio: [Float]? {
        get { state.withLockUnchecked { $0.audio } }
        set { state.withLockUnchecked { $0.audio = newValue } }
    }

    /// Texts, whole numbers, numbers and booleans.
    func add(_ name: String, _ fields: [String: Any] = [:]) {
        let time = ProcessInfo.processInfo.systemUptime - start
        state.withLockUnchecked { state in
            if !state.isClosed { state.events.append(Event(time: time, name: name, fields: fields)) }
        }
    }

    /// A check that found no speech, in seconds of the recording. Those that follow each other are one event.
    func nobodySpoke(from: Double, to: Double) {
        let time = ProcessInfo.processInfo.systemUptime - start
        state.withLockUnchecked { state in
            guard !state.isClosed else { return }
            if let last = state.events.last, last.name == "nobody", let count = last.fields["count"] as? Int {
                state.events[state.events.count - 1].fields["count"] = count + 1
                state.events[state.events.count - 1].fields["to"] = to
            } else {
                state.events.append(Event(time: time, name: "nobody", fields: ["count": 1, "from": from, "to": to]))
            }
        }
    }

    /// A guess or its text was not used, although it has more than the screen: why, and by how many letters.
    /// One event for each reason until something is typed or deleted, although guesses come in between.
    func held(_ reason: String, behind: Int) {
        let time = ProcessInfo.processInfo.systemUptime - start
        state.withLockUnchecked { state in
            guard !state.isClosed else { return }
            for index in state.events.indices.reversed() {
                guard ["held", "guess", "nobody"].contains(state.events[index].name) else { break }
                guard state.events[index].name == "held", state.events[index].fields["reason"] as? String == reason else { continue }
                state.events[index].fields["count"] = (state.events[index].fields["count"] as? Int ?? 0) + 1
                state.events[index].fields["behind"] = behind
                state.events[index].fields["until"] = Self.rounded(time)
                return
            }
            state.events.append(Event(time: time, name: "held", fields: ["reason": reason, "behind": behind, "count": 1]))
        }
    }

    func typed(_ text: String) { add("type", ["text": text]) }

    /// Backspaces that follow each other are one event, with the letters in the order they stood.
    func deleted(_ letter: String) {
        let time = ProcessInfo.processInfo.systemUptime - start
        state.withLockUnchecked { state in
            guard !state.isClosed else { return }
            if var last = state.events.last, last.name == "delete" {
                last.fields["count"] = (last.fields["count"] as? Int ?? 0) + 1
                last.fields["text"] = letter + (last.fields["text"] as? String ?? "")
                last.fields["until"] = Self.rounded(time)
                state.events[state.events.count - 1] = last
            } else {
                state.events.append(Event(time: time, name: "delete", fields: ["count": 1, "text": letter]))
            }
        }
    }

    /// The dictation is over. Only then is it kept, and only once.
    func close(_ result: String) {
        add("result", ["result": result])
        let wasClosed = state.withLockUnchecked { state in
            defer { state.isClosed = true }
            return state.isClosed
        }
        if !wasClosed { onClose(self) }
    }

    /// One JSON object for each event, without line breaks.
    func lines() throws -> [Data] {
        try state.withLockUnchecked { $0.events }.map { event in
            var object = event.fields.mapValues { ($0 as? Double).map(Self.rounded) ?? $0 }
            object["t"] = Self.rounded(event.time)
            object["event"] = event.name
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        }
    }

    private static func rounded(_ value: Double) -> Double { (value * 1_000).rounded() / 1_000 }
}
