import Foundation
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// In folders of their own; the setting of this Mac is neither read nor changed.
@Suite struct KeepRecordingsSettingTests {
    @Test func onlyARealTrueSwitchesItOn() {
        #expect(KeepRecordingsSetting.isOn(kCFBooleanTrue))
        #expect(KeepRecordingsSetting.isOn(true as NSNumber))
        for value in [nil, kCFBooleanFalse, "true" as CFString, "YES" as CFString, 1 as NSNumber, 1.0 as NSNumber, ["a"] as CFArray] as [CFTypeRef?] {
            #expect(!KeepRecordingsSetting.isOn(value), "\(String(describing: value))")
        }
    }

    /// Not from arguments, registered defaults or the settings for all apps, and never without the app.
    @Test func otherSourcesDoNotCount() {
        #expect(!KeepRecordingsSetting.isOn(for: nil))
        UserDefaults.standard.register(defaults: ["KeepRecordings": true])
        // Reads only: a name that no app has.
        #expect(!KeepRecordingsSetting.isOn(for: "local.globedictate.no-such-app"))
        #expect(KeepRecordingsSetting.isOn(for: "app") { key, app in
            key as String == "KeepRecordings" && app as String == "app" ? kCFBooleanTrue : nil
        })
    }

    /// Only the trial mode writes the setting, which asks first. Nothing else in the app or its update does.
    @Test func onlyTheTrialModeSwitchesItOn() throws {
        let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var users: [String] = [], writers: [String] = []
        for folder in ["Sources", "scripts", "Resources"] {
            let files = try #require(FileManager.default.enumerator(at: repository.appending(path: folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where ["swift", "sh", "py", "strings", "plist"].contains(file.pathExtension) {
                let source = try String(contentsOf: file, encoding: .utf8)
                if source.contains("KeepRecordings\"") { users.append(file.lastPathComponent) }
                if source.contains("CFPreferencesSet") { writers.append(file.lastPathComponent) }
            }
        }
        #expect(users == ["KeepRecordingsSetting.swift"])
        #expect(writers == ["TrialMode.swift"])
        let source = try String(contentsOf: repository.appending(path: "Sources/GlobeDictate/KeepRecordingsSetting.swift"), encoding: .utf8)
        #expect(!source.contains("UserDefaults"))
    }
}

struct KeptDictationsTests {
    private let base = FileManager.default.temporaryDirectory.appending(path: "kept-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var root: URL { base.appending(path: "recordings", directoryHint: .isDirectory) }
    private let files = FileManager.default
    private let day = 86_400.0

    private func store(limit: Int = 500_000_000) -> KeptDictations { KeptDictations(root: root, sizeLimit: limit) }

    private func journal(at date: Date = .now, samples: [Float]? = [0, 0.5, -0.5, 1]) -> DictationJournal {
        let journal = DictationJournal(date: date, details: ["version": "1.2.3"])
        journal.audio = samples
        return journal
    }

    private func names() -> [String] { ((try? files.contentsOfDirectory(atPath: root.path)) ?? []).sorted() }

    private func mode(_ url: URL) throws -> Int {
        try #require(files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    /// A folder as the app makes it.
    private func make(_ name: String, bytes: Int = 10) throws -> URL {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: bytes).write(to: folder.appending(path: "audio.wav"))
        try Data("{}\n".utf8).write(to: folder.appending(path: "events.jsonl"))
        return folder
    }

    @Test func dictationIsKeptForTheUserOnly() throws {
        defer { try? files.removeItem(at: base) }
        let journal = journal(samples: [Float](repeating: 0.25, count: 1_600))
        journal.add("final", ["text": "Merhaba \"dünya\"\n"])
        store().keep(journal)
        let folder = root.appending(path: try #require(names().first))
        #expect(names().count == 1)
        #expect(folder.lastPathComponent == KeptDictations.name(of: journal.date))
        #expect(try mode(root) == 0o700 && mode(folder) == 0o700)
        for name in ["audio.wav", "events.jsonl"] { #expect(try mode(folder.appending(path: name)) == 0o600) }
        #expect(try files.contentsOfDirectory(atPath: folder.path).sorted() == ["audio.wav", "events.jsonl"])
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // The very file that the final transcription gets.
        let sent = base.appending(path: "sent.wav")
        try WAVWriter.write(samples: [Float](repeating: 0.25, count: 1_600), sampleRate: 16_000, to: sent)
        #expect(try Data(contentsOf: folder.appending(path: "audio.wav")) == Data(contentsOf: sent))
        let lines = try String(contentsOf: folder.appending(path: "events.jsonl"), encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        let events = try lines.map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        #expect(events[0]["event"] as? String == "start" && events[0]["version"] as? String == "1.2.3" && events[0]["t"] as? Double == 0)
        #expect(events[1]["event"] as? String == "final" && events[1]["text"] as? String == "Merhaba \"dünya\"\n")
    }

    @Test func twoOfTheSameSecondAreBothKept() {
        defer { try? files.removeItem(at: base) }
        let date = Date.now
        for _ in 0..<3 { store().keep(journal(at: date)) }
        let name = KeptDictations.name(of: date)
        #expect(names() == [name, name + "-2", name + "-3"])
    }

    @Test func oldOnesAreDeletedAndThenTheOldestUntilTheRestFits() throws {
        defer { try? files.removeItem(at: base) }
        let now = Date.now
        func name(_ days: Double) -> String { KeptDictations.name(of: now.addingTimeInterval(-days * day)) }
        for days in [8, 7.1, 6.9, 3, 2, 1] { _ = try make(name(days), bytes: 1_000) }
        store().clean(now: now)
        #expect(names() == [name(6.9), name(3), name(2), name(1)])
        store(limit: 2_100).clean(now: now)
        #expect(names() == [name(2), name(1)])
        // A new one takes the place of the oldest.
        store(limit: 2_100).keep(journal(at: now, samples: [Float](repeating: 0, count: 400)))
        #expect(names() == [name(1), name(0)])
    }

    /// Whatever else is in that place is not the app's to delete.
    @Test func onlyOwnFoldersAreDeleted() throws {
        defer { try? files.removeItem(at: base) }
        let old = KeptDictations.name(of: .now.addingTimeInterval(-30 * day))
        let elsewhere = base.appending(path: "elsewhere", directoryHint: .isDirectory)
        try files.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data(count: 5).write(to: elsewhere.appending(path: "audio.wav"))
        let mixed = try make(old)
        try Data(count: 5).write(to: mixed.appending(path: "notes.txt"))
        _ = try make("My recordings")
        _ = try make("2020-13-45_99-99-99")
        try Data(count: 5).write(to: root.appending(path: "2020-01-01_10-00-00"))
        try files.createSymbolicLink(at: root.appending(path: "2020-01-02_10-00-00"), withDestinationURL: elsewhere)
        let linked = root.appending(path: "2020-01-03_10-00-00", directoryHint: .isDirectory)
        try files.createDirectory(at: linked, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: linked.appending(path: "audio.wav"), withDestinationURL: elsewhere.appending(path: "audio.wav"))
        store().clean(now: .now)
        // The link in our own folder goes, what it points to stays.
        #expect(files.fileExists(atPath: elsewhere.appending(path: "audio.wav").path))
        #expect(!files.fileExists(atPath: linked.path))
        #expect(names() == ["2020-01-01_10-00-00", "2020-01-02_10-00-00", "2020-13-45_99-99-99", old, "My recordings"].sorted())
        #expect(try files.contentsOfDirectory(atPath: mixed.path) == ["notes.txt"])
    }

    /// The folder itself may have been replaced by a link.
    @Test func linkInPlaceOfTheFolderIsLeftAlone() throws {
        defer { try? files.removeItem(at: base) }
        let elsewhere = base.appending(path: "elsewhere/2020-01-01_10-00-00", directoryHint: .isDirectory)
        try files.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data(count: 5).write(to: elsewhere.appending(path: "audio.wav"))
        try files.createSymbolicLink(at: root, withDestinationURL: elsewhere.deletingLastPathComponent())
        store().clean(now: .now)
        store().keep(journal())
        #expect(try files.contentsOfDirectory(atPath: elsewhere.path) == ["audio.wav"])
        #expect(try files.contentsOfDirectory(atPath: elsewhere.deletingLastPathComponent().path).count == 1)
    }

    /// Errors cost the recording, nothing else, and leave no half of it.
    @Test func errorsLeaveNothingBehind() throws {
        defer { try? files.removeItem(at: base) }
        try files.createDirectory(at: base, withIntermediateDirectories: true)
        try Data().write(to: root)
        store().keep(journal())
        #expect(try Data(contentsOf: root).isEmpty)
        try files.removeItem(at: root)
        var full = store()
        full.write = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        full.keep(journal())
        #expect(names().isEmpty)
    }

    @Test func cleaningMakesNoFolder() {
        store().clean(now: .now)
        #expect(!files.fileExists(atPath: base.path))
    }

    /// Off: no journal, so nothing to write, and no folder.
    @MainActor @Test func nothingHappensWhileItIsOff() async {
        let keeper = DictationKeeper(store: store(), isOn: { false })
        keeper.cleanUp()
        #expect(keeper.begin([:]) == nil)
        keeper.dictationEnded()
        keeper.finish()
        #expect(!files.fileExists(atPath: base.path))
    }

    /// Asked for each dictation. What is there is cleaned also while it is off.
    @MainActor @Test func settingTakesEffectWithTheNextDictation() async throws {
        defer { try? files.removeItem(at: base) }
        var isOn = true
        let keeper = DictationKeeper(store: store(), isOn: { isOn })
        let first = try #require(keeper.begin(["version": "1"]))
        isOn = false
        first.audio = [0, 1]
        first.close("completed")
        first.close("again")
        #expect(keeper.begin([:]) == nil)
        keeper.finish()
        #expect(names().count == 1)
        let text = try String(contentsOf: root.appending(path: names()[0] + "/events.jsonl"), encoding: .utf8)
        #expect(text.contains("\"completed\"") && !text.contains("again"))
        let old = KeptDictations.name(of: .now.addingTimeInterval(-8 * day))
        _ = try make(old)
        keeper.dictationEnded()
        keeper.finish()
        #expect(names().count == 1 && !names().contains(old))
    }

    /// A short press: closed by nobody.
    @MainActor @Test func dictationThatIsNotClosedIsNotKept() {
        let keeper = DictationKeeper(store: store(), isOn: { true })
        var journal = keeper.begin([:])
        journal?.add("guess", ["text": "a"])
        journal = nil
        keeper.finish()
        #expect(names().isEmpty)
    }

    /// In noise there are twenty a second.
    @Test func checksWithoutSpeechInARowAreOneEvent() throws {
        let journal = journal()
        for index in 0..<5 { journal.nobodySpoke(from: Double(index), to: Double(index) + 0.5) }
        journal.add("guess", ["text": "bir"])
        journal.nobodySpoke(from: 7, to: 8)
        let events = try journal.lines().dropFirst().map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        #expect(events.map { $0["event"] as? String } == ["nobody", "guess", "nobody"])
        #expect(events[0]["count"] as? Int == 5 && events[0]["from"] as? Double == 0 && events[0]["to"] as? Double == 4.5)
        #expect(events[2]["count"] as? Int == 1 && events[2]["to"] as? Double == 8)
    }

    /// On the night of a clock change some local times do not exist, but a recording from another time
    /// zone may be named so.
    @Test func timesThatDoNotExistHereAreDatesAsWell() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let gap = try #require(KeptDictations.date(of: "2026-03-29_02-30-00", in: berlin))
        let before = try #require(KeptDictations.date(of: "2026-03-29_01-30-00", in: berlin))
        let after = try #require(KeptDictations.date(of: "2026-03-29_03-30-00-2", in: berlin))
        #expect(before.timeIntervalSince1970 == 1_774_744_200)  // 00:30 UTC
        #expect(after.timeIntervalSince(before) == 3_600)
        #expect((before...after).contains(gap))
        #expect(KeptDictations.date(of: "2026-02-30_10-00-00", in: berlin) == nil)
        #expect(KeptDictations.date(of: "2020-13-45_99-99-99", in: berlin) == nil)
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        #expect(KeptDictations.date(of: KeptDictations.name(of: now)) == now)
    }

    /// One for each reason and standstill, although guesses come in between.
    @Test func whatHeldTheTextUpIsOneEvent() throws {
        let journal = journal()
        for behind in [20, 40, 60] {
            journal.add("guess", ["text": "a"])
            journal.held("rejected-no-joint", behind: behind)
        }
        journal.held("letters-lost", behind: 5)
        journal.held("rejected-no-joint", behind: 70)
        journal.typed("b")
        journal.held("rejected-no-joint", behind: 9)
        let events = try journal.lines().map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
            .filter { $0["event"] as? String == "held" }
        #expect(events.map { $0["reason"] as? String } == ["rejected-no-joint", "letters-lost", "rejected-no-joint"])
        #expect(events.map { $0["count"] as? Int } == [4, 1, 1])
        #expect(events.map { $0["behind"] as? Int } == [70, 5, 9])
        #expect(events[0]["until"] is Double && events.allSatisfy { $0["text"] == nil })
    }

    @Test func backspacesInARowAreOneEvent() throws {
        let journal = journal()
        journal.typed("bir iki")
        for letter in ["i", "k", "i"] { journal.deleted(letter) }
        journal.typed("üç")
        let events = try journal.lines().dropFirst().map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        #expect(events.map { $0["event"] as? String } == ["type", "delete", "type"])
        #expect(events[1]["text"] as? String == "iki" && events[1]["count"] as? Int == 3)
    }
}

/// The script must understand what the app writes.
@Test func scriptReadsKeptDictations() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "kept-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let journal = DictationJournal(date: .now, details: ["version": "1.2.3"])
    journal.audio = [Float](repeating: 0.1, count: 24_000)
    journal.add("target", ["kind": "terminal", "app": "com.example.terminal"])
    journal.add("guess", ["from": 0.0, "to": 1.2, "cost": 0.15, "text": "bir ikki", "in-pause": false])
    journal.add("preparation", ["from": 0.0, "to": 36.5, "end": 24.2, "cost": 0.8])
    for _ in 0..<3 { journal.nobodySpoke(from: 1.2, to: 1.9) }
    journal.typed("bir ikki")
    for letter in ["i", "k"] { journal.deleted(letter) }
    journal.typed("i üç \u{1b}[31m")
    journal.add("final", ["text": "Bir iki üç"])
    journal.add("typing-ended", ["word": "completed"])
    journal.close("completed")
    KeptDictations(root: root).keep(journal)
    let script = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "scripts/recordings.py")
    func run(_ arguments: String...) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["python3", "-B", script.path, "--folder", root.path] + arguments
        process.standardOutput = pipe
        try process.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self)
    }
    let list = try run("list")
    for part in [KeptDictations.name(of: journal.date), "1.5 s", "completed", "com.example.terminal", "Bir iki üç"] { #expect(list.contains(part), "\(part)") }
    let shown = try run("show")
    for part in ["0.0-1.2 s, took 0.15 s", "\"bir ikki\"", "delete  2  \"ki\"", "nobody  1.2-1.9 s, asked 3 times", "final   0.0-36.5 s, took 0.80 s, final text ready up to 24.2 s", "typed in the end: \"bir iki üç"] { #expect(shown.contains(part), "\(part)") }
    #expect(!shown.contains("\u{1b}"))
}
