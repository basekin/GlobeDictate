import AppKit
import AVFoundation
import GlobeDictateCore
import Testing
import os
@testable import GlobeDictate

private let isWanted = ProcessInfo.processInfo.environment["GLOBE_SIMULATION"] != nil
private let isScreenWanted = ProcessInfo.processInfo.environment["GLOBE_SIMULATION"] == "screen"

/// A recording that grows in real time.
private final class SpokenAudio: RecordedAudio {
    private let audio: [Float]
    private let start: ContinuousClock.Instant

    init(_ audio: [Float], since start: ContinuousClock.Instant) {
        self.audio = audio
        self.start = start
    }

    func samples(from first: Int) -> [Float] {
        let recorded = min(audio.count, Int((ContinuousClock.now - start) / .seconds(1) * 16_000))
        return Array(audio[min(first, recorded)..<recorded])
    }
}

/// Speaks recordings to the real sidecar in real time and has them typed into a text view of this
/// process. Nothing is posted and no window is shown. Takes some minutes:
/// `GLOBE_SIMULATION=1 swift test --filter LiveSimulation`. With `GLOBE_SIMULATION=screen` it also
/// prints what is on the screen every 100 ms.
@MainActor
@Suite(.serialized, .enabled(if: isWanted))
final class LiveSimulationTests {
    private struct Clip: Decodable {
        struct Word: Decodable {
            let text: String
            let start: Double
            let end: Double

            init(from decoder: Decoder) throws {
                var values = try decoder.unkeyedContainer()
                text = try values.decode(String.self)
                start = try values.decode(Double.self)
                end = try values.decode(Double.self)
            }
        }

        let text: String
        let lang: String
        let words: [Word]
    }

    private struct Run {
        var typed = ""
        /// What was on the screen since when, up to the release.
        var screen: [(time: Double, text: String)] = []
        var questions = 0
        var finalDeletions = 0
        var beforeRelease = ""
        var releaseToText = 0.0
        var releaseToTyped = 0.0
        var guesses = 0
        var result = LiveTyper.Result.neverStarted
    }

    /// How the text came to the screen while the user was speaking.
    private struct Flow {
        /// From a word's start to its first letter, and from its end to all of it.
        var starts: [Double] = []
        var ends: [Double] = []
        /// Corrections within the last two words, and further back.
        var near = 0
        var far = 0
        var deleted = 0
        var longestBurst = 0

        init(_ screen: [(time: Double, text: String)], _ words: [Clip.Word]) {
            func key(_ word: some StringProtocol) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
            var starts: [Int: Double] = [:], ends: [Int: Double] = [:]
            var old = "", full = ""
            for (time, text) in screen {
                if text.count < old.count {
                    if full.isEmpty { full = old }
                } else {
                    if !full.isEmpty { correct(full, to: old) }
                    full = ""
                    longestBurst = max(longestBurst, text.count - old.count)
                }
                old = text
                for (index, word) in text.split(separator: " ").enumerated().suffix(4) where index < words.count {
                    let shown = key(word), spoken = key(words[index].text)
                    if starts[index] == nil, shown.first == spoken.first { starts[index] = time - words[index].start }
                    if ends[index] == nil, shown == spoken { ends[index] = time - words[index].end }
                }
            }
            if !full.isEmpty { correct(full, to: old) }
            self.starts = Array(starts.values)
            self.ends = Array(ends.values)
        }

        private mutating func correct(_ full: String, to rest: String) {
            let gone = full.dropFirst(rest.count)
            deleted += gone.count
            if gone.split(separator: " ").count > 2 { far += 1 } else { near += 1 }
        }
    }

    private static let repository = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let python = URL.applicationSupportDirectory.appending(path: "GlobeDictate/venv/bin/python")
    private let folder = FileManager.default.temporaryDirectory.appending(path: "simulation-\(UUID().uuidString)")
    private let source = CGEventSource(stateID: .privateState)!

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private func output(_ executable: URL, _ arguments: [String]) throws -> Data {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return data
    }

    private func say(_ text: String, voice: String, rate: Int? = nil, as name: String) throws -> URL {
        let url = folder.appending(path: name)
        let pace = rate.map { ["-r", String($0)] } ?? []
        _ = try output(URL(filePath: "/usr/bin/say"), ["-v", voice] + pace + ["-o", url.path, "--data-format=LEI16@16000", text])
        return url
    }

    /// A second before the speech, quiet noise all the time, and a breath in every pause.
    private func withBreaths(_ wav: URL, as name: String) throws -> URL {
        var random = SystemRandomNumberGenerator()
        var audio = [Float](repeating: 0, count: 16_000) + (try samples(of: wav))
        let block = 800
        let quiet = stride(from: 0, to: audio.count - block, by: block).map { start in
            audio[start..<start + block].allSatisfy { abs($0) < 0.01 }
        }
        for index in audio.indices { audio[index] += .random(in: -0.0025...0.0025, using: &random) }
        var first = 0
        while first < quiet.count {
            guard quiet[first] else { first += 1; continue }
            let end = quiet[first...].firstIndex(of: false) ?? quiet.count
            let length = min(10, end - first - 3) * block
            if length >= 6 * block {
                let start = (first + end) * block / 2 - length / 2
                for offset in 0..<length {
                    let loudness = 0.03 * sin(Float.pi * Float(offset) / Float(length))
                    audio[start + offset] += .random(in: -loudness...loudness, using: &random)
                }
            }
            first = end
        }
        let url = folder.appending(path: name)
        try WAVWriter.write(samples: audio, sampleRate: 16_000, to: url)
        return url
    }

    private func samples(of wav: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: wav)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    private func makeView() -> (NSWindow, NSTextView) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        window.contentView = view
        window.makeFirstResponder(view)
        view.inputContext?.activate()
        return (window, view)
    }

    /// `change` is applied to the final text.
    private func simulate(
        _ audio: [Float], live: Bool, _ transcriber: SidecarTranscriber,
        change: (String) -> String = { $0 }
    ) async throws -> Run {
        var run = Run()
        let (window, view) = makeView()
        defer { window.close() }
        let start = ContinuousClock.now
        func now() -> Double { (ContinuousClock.now - start) / .seconds(1) }
        var isReleased = false

        let typer = LiveTyper(system: .init(
            mayType: { true }, frontApp: { 1 }, focus: { DispatchQueue.main.sync { run.questions += 1 }; return Focus(app: 1) }, target: { _ in .textField },
            input: { _ in InputSnapshot(keyDowns: 0, keyUps: 0, clicks: 0, hotkeyPresses: 1, isHotkeyDown: true) },
            caret: { _, length in
                DispatchQueue.main.sync {
                    run.questions += 1
                    let selection = view.selectedRange(), start = max(0, selection.location - length)
                    return CaretReading(
                        position: selection.location, selectedLength: selection.length,
                        textBefore: (view.string as NSString)
                            .substring(with: NSRange(location: start, length: selection.location - start))
                    )
                }
            },
            post: { [source] typedKey in
                DispatchQueue.main.sync {
                    typedKey.events(from: source).compactMap(NSEvent.init(cgEvent:)).forEach {
                        if $0.type == .keyDown { view.keyDown(with: $0) }
                    }
                    if !isReleased {
                        run.screen.append((now(), view.string))
                    } else if typedKey == .backspace {
                        run.finalDeletions += 1
                    }
                }
                return true
            }
        ))
        let recorded = { min(audio.count, Int(now() * 16_000)) }
        let dictation = live ? LiveDictation(audio: SpokenAudio(audio, since: start), typer: typer, surroundings: .init(
            canGuess: { true },
            guess: { run.guesses += 1; transcriber.guess($0, language: $1, completion: $2) },
            prepare: { transcriber.prepare($0, from: $1, completion: $2) },
            canBegin: { true }
        )) : nil

        while live, recorded() < audio.count { try await Task.sleep(for: .milliseconds(5)) }
        dictation?.stopGuessing()
        let released = now()
        // The app waits up to 0.15 s for the last audio buffer here, with or without live typing.
        let wav = folder.appending(path: "final.wav")
        try WAVWriter.write(samples: audio, sampleRate: 16_000, to: wav)
        run.beforeRelease = view.string
        run.screen.removeAll { $0.time > released }
        let text: String = change(try await withCheckedThrowingContinuation { done in
            transcriber.transcribe(wav) { result in
                isReleased = true
                done.resume(with: result)
            }
        })
        run.releaseToText = now() - released
        if let dictation {
            let result = await withCheckedContinuation { done in dictation.finish(with: text) { done.resume(returning: $0) } }
            if result == .neverStarted { view.string = text + " " }
            run.result = result
        } else {
            view.string = text + " "
        }
        run.releaseToTyped = now() - released
        run.typed = view.string
        return run
    }

    private func transcriber() async -> SidecarTranscriber {
        let transcriber = SidecarTranscriber(model: WhisperModel.turbo.rawValue, configuration: .init(
            python: Self.python, script: Self.repository.appending(path: "sidecar/whisper_server.py")
        ))
        var isReady = false
        transcriber.onReady = { isReady = true }
        transcriber.start()
        #expect(await eventually(timeout: 90) { isReady })
        return transcriber
    }

    private func describe(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "-" }
        let sorted = values.sorted()
        return String(format: "median %.2f, 90%% %.2f, max %.2f", sorted[sorted.count / 2], sorted[sorted.count * 9 / 10], sorted.last!)
    }

    private func letters(_ text: String) -> String { text.lowercased().filter(\.isLetter) }

    private func printScreen(_ screen: [(time: Double, text: String)], until end: Double) {
        for time in stride(from: 0, to: end, by: 0.1) {
            print(String(format: "SCREEN %5.1f ", time) + "|" + (screen.last { $0.time <= time }?.text.suffix(90) ?? ""))
        }
    }

    @Test(.timeLimit(.minutes(20)))
    func spokenClipsAreTypedLive() async throws {
        let turkish = try say("""
            Merhaba, bugün yeni özelliği deniyorum. [[slnc 900]] Önce veritabanındaki tabloları kontrol et, sonra eksik \
            olan satırları bul ve bana kısa bir özet çıkar. [[slnc 1300]] Eğer bir hata görürsen hemen düzeltme, önce \
            bana sor. [[slnc 700]] Ayrıca testleri çalıştır ve sonuçları bir dosyaya yaz. [[slnc 1000]] Son olarak \
            değişiklikleri kaydet ama henüz gönderme, çünkü ben de bir kez gözden geçirmek istiyorum.
            """, voice: "Yelda", as: "tr-long.wav")
        let english = try say("""
            Please open the project and look at the failing tests. [[slnc 1000]] I think the problem is in the date \
            parser, because it ignores the time zone. [[slnc 1200]] Write a small test first, then fix the function. \
            [[slnc 800]] When you are done, run the whole suite again and tell me how long it takes.
            """, voice: "Samantha", as: "en-long.wav")
        let dense = """
            Dün akşam arkadaşlarla uzun uzun konuştuk ve sonunda tatile birlikte gitmeye karar verdik ama herkesin \
            izni farklı günlere denk geldiği için önce bir takvim hazırlamamız gerekiyor. [[slnc 600]] Sen de uygun \
            olduğun haftaları bana yazarsan akşam eve gidince hepsini bir listede toplayıp otellere bakmaya başlarım.
            """
        let denseEnglish = """
            I wanted to let you know that the meeting has been moved to Thursday afternoon, so we have a little more \
            time to prepare the slides and go through the numbers once more. [[slnc 500]] If you could send me the \
            latest version of the report before lunch tomorrow, I will add my comments and share it with the team.
            """
        let more = [
            try say(dense, voice: "Yelda", as: "tr-dense.wav"),
            try say(dense, voice: "Yelda", rate: 260, as: "tr-dense-fast.wav"),
            try say(denseEnglish, voice: "Daniel", as: "en-dense.wav"),
            try say(denseEnglish, voice: "Samantha", rate: 260, as: "en-dense-fast.wav"),
            try withBreaths(turkish, as: "tr-breaths.wav"), try withBreaths(english, as: "en-breaths.wav"),
        ]
        let fixtures = Self.repository.appending(path: "sidecar/tests/fixtures")
        let wavs = [fixtures.appending(path: "tr.wav"), fixtures.appending(path: "en.wav"), turkish, english] + more
        let script = Self.repository.appending(path: "sidecar/tests/word_times.py")
        let clips = try JSONDecoder().decode([Clip].self, from: output(Self.python, ["-B", script.path] + wavs.map(\.path)))

        let transcriber = await transcriber()
        defer { transcriber.stop() }
        for (wav, clip) in zip(wavs, clips) {
            let audio = try samples(of: wav)
            let old = try await simulate(audio, live: false, transcriber)
            let new = try await simulate(audio, live: true, transcriber)
            #expect(new.result == .completed && letters(new.typed) == letters(old.typed))
            // Punctuation too far back to correct stays as it was typed.
            if new.typed != old.typed { print("SIM differs from the plain final text\n  live \(new.typed)\n  old  \(old.typed)") }
            // In noise the last bit of a sample may decide on a full stop.
            #expect(letters(old.typed) == letters(clip.text))
            let flow = Flow(new.screen, clip.words), length = Double(audio.count) / 16_000
            print("""
                SIM \(wav.lastPathComponent) \(String(format: "%.1f", length)) s, \(new.guesses) guesses
                SIM   word start to first letter: \(describe(flow.starts)); word end to whole word: \(describe(flow.ends)); \(flow.ends.count)/\(clip.words.count) words
                SIM   first letter of all \(String(format: "%.2f", (new.screen.first?.time ?? 0) - (clip.words.first?.start ?? 0))) s after the speech began
                SIM   corrections: \(flow.near) in the last two words, \(flow.far) further back; \(String(format: "%.1f", Double(flow.deleted) / length)) characters deleted per second; \(new.finalDeletions) at the end
                SIM   most characters in one key \(flow.longestBurst); \(String(format: "%.0f", Double(new.questions) / length)) questions to the app per second
                SIM   on screen at release: \(new.beforeRelease)
                SIM   final:                \(new.typed)
                SIM   \(String(format: "release to final: old %.2f; live %.2f, of which typing %.2f", old.releaseToTyped, new.releaseToTyped, new.releaseToTyped - new.releaseToText))
                """)
            // Breaths and noise are no words.
            if let first = new.screen.first, let word = clip.words.first { #expect(first.time > word.start) }
            if isScreenWanted { printScreen(new.screen, until: length) }
        }

        // Releases at many moments, as a guess may or may not be under way.
        let long = try samples(of: turkish), longEnglish = try samples(of: english)
        let ends = stride(from: 1.6, to: 9, by: 0.37).map { (long, $0) }
            + [12.3, 15.1, 18.4, 20.9, 23.7, 26.2, 28.5].map { (long, $0) }
            + [6.3, 9.9, 13.2, 16.4].map { (longEnglish, $0) }
        var old: [Double] = [], new: [Double] = [], typing: [Double] = [], deletions: [Int] = []
        var interruptions = 0, pastes = 0
        for (audio, end) in ends {
            let part = Array(audio[..<Int(end * 16_000)])
            let with = try await simulate(part, live: true, transcriber)
            let without = try await simulate(part, live: false, transcriber)
            if with.result == .neverStarted { pastes += 1 }
            if with.result == .interrupted {
                interruptions += 1
            } else if with.typed != without.typed {
                print("SIM differs\n  live \(with.typed)\n  old  \(without.typed)")
                #expect(letters(with.typed) == letters(without.typed))
            }
            new.append(with.releaseToTyped)
            old.append(without.releaseToTyped)
            typing.append(with.releaseToTyped - with.releaseToText)
            deletions.append(with.finalDeletions)
        }
        print("SIM \(old.count) releases, release to final: old \(describe(old)); live \(describe(new))")
        print("SIM   final typing \(describe(typing)); deleted at the end \(deletions.sorted()); left on the clipboard \(interruptions); nothing typed before the end \(pastes)")

        // Final texts that differ from what was typed, in the first 12 s of the long clip.
        let part = Array(long[..<(12 * 16_000)])
        let changes: [(String, (String) -> String)] = [
            ("another first word", { "Selam" + $0.dropFirst(7) }),
            ("first letter in lower case", { $0.prefix(1).lowercased() + $0.dropFirst() }),
            ("another word 60 characters back", { text in
                var words = text.split(separator: " ").map(String.init)
                var length = 0
                let index = words.lastIndex { length += $0.count + 1; return length > 60 } ?? 0
                words[index] = "başka"
                return words.joined(separator: " ")
            }),
            ("another last word", { $0.split(separator: " ").dropLast().joined(separator: " ") + " başka" }),
        ]
        for (name, change) in changes {
            let run = try await simulate(part, live: true, transcriber, change: change)
            print("SIM final with \(name): \(run.result), \(run.finalDeletions) deleted, typing \(String(format: "%.2f", run.releaseToTyped - run.releaseToText)) s")
            #expect(run.finalDeletions <= LiveTypingPlan.maxDeletions)
        }
    }
}
