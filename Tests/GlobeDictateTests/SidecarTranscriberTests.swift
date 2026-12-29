import Foundation
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// Runs the transcriber against shell scripts that stand in for the Python server.
@MainActor
@Suite(.serialized)
final class SidecarTranscriberTests {
    private let folder: URL
    private let wav: URL
    private var readyCount = 0
    private var crashCount = 0

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "sidecar-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        wav = folder.appending(path: "a.wav")
        try Data(count: 44).write(to: wav)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeTranscriber(
        _ body: String, readyTimeout: Double = 10, replyTimeout: Double = 10
    ) throws -> SidecarTranscriber {
        let server = folder.appending(path: "server.sh")
        try Data("#!/bin/bash\n\(body)\n".utf8).write(to: server)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        let transcriber = SidecarTranscriber(
            model: "test/model",
            configuration: .init(
                python: server, script: server, weights: [], readyTimeout: readyTimeout, replyTimeout: replyTimeout
            )
        )
        transcriber.onReady = { self.readyCount += 1 }
        transcriber.onCrash = { self.crashCount += 1 }
        return transcriber
    }

    private static let ready = #"echo '{"ready": true}'"#

    @Test func passesArgumentsAndOfflineFlag() async throws {
        let t = try makeTranscriber(##"[ "$HF_HUB_OFFLINE $1 $2 $4 $5" = "1 -I -B --model test/model" ] && \##(Self.ready); cat >/dev/null"##)
        t.start()
        #expect(await eventually { self.readyCount == 1 })
        t.stop()
    }

    @Test func answersArriveInPiecesAndNoiseIsIgnored() async throws {
        let t = try makeTranscriber("""
            head -c 300000 /dev/zero | tr '\\0' 'x' >&2
            printf '{"rea'; sleep 0.05; printf 'dy": true}\\nnot json\\n{"id": 99, "text": "old"}\\n'
            read line
            printf '{"id": 1, "text": "merhaba dü'; sleep 0.05; printf 'nya", "lang": "tr", "ms": 5}\\n'
            read line
            printf '{"id": 2, "error": "bad"}\\n'
            read line
            printf '{"id": 3}\\n'
            cat >/dev/null
            """)
        t.start()
        #expect(await eventually { self.readyCount == 1 })
        var texts: [String?] = []
        for expected in 1...3 {
            t.transcribe(wav) { texts.append(try? $0.get()) }
            #expect(await eventually { texts.count == expected })
        }
        #expect(texts == ["merhaba dünya", nil, nil])
        #expect(crashCount == 0)
        t.stop()
    }

    /// A release may come while a guess is under way. Its failure is not one of the dictation.
    @Test func finalRequestFollowsAGuessThatIsStillUnderWay() async throws {
        let t = try makeTranscriber("""
            \(Self.ready)
            read guess; read final
            [[ "$guess" == *'"partial":true'* && "$guess" == *'"lang":"tr"'* && "$final" != *partial* ]] || exit 1
            echo '{"id": 1, "error": "bad"}'
            echo '{"id": 2, "text": "son", "lang": "tr", "ms": 5}'
            read guess
            echo '{"id": 3, "text": "yeni", "lang": "en", "ms": 5}'
            cat >/dev/null
            """)
        t.start()
        #expect(await eventually { self.readyCount == 1 })
        var answers: [String] = []
        t.guess(wav, language: "tr") { answers.append((try? $0.get().text) ?? "failed") }
        t.guess(wav, language: "tr") { answers.append((try? $0.get().text) ?? "refused") }
        t.transcribe(wav) { answers.append((try? $0.get()) ?? "failed") }
        #expect(await eventually { answers.count == 3 })
        #expect(answers == ["refused", "failed", "son"])
        var guess: Guess?
        t.guess(wav, language: nil) { guess = try? $0.get() }
        #expect(await eventually { guess == Guess(text: "yeni", language: "en") })
        #expect(crashCount == 0)
        t.stop()
    }

    @Test func preparationNamesItsPositionAndTellsHowFarItCame() async throws {
        let t = try makeTranscriber("""
            \(Self.ready)
            read first
            [[ "$first" == *'"prepare":320000'* && "$first" != *partial* ]] || exit 1
            echo '{"id": 1, "text": "", "lang": null, "ms": 5, "end": 640000, "settled": "Bir iki."}'
            read second
            read guess
            echo '{"id": 3, "text": "bir", "lang": "tr", "ms": 5}'
            sleep 0.2
            echo '{"id": 2, "error": "bad"}'
            read third
            echo '{"id": 4, "text": "", "lang": null, "ms": 5, "end": 0, "settled": null}'
            cat >/dev/null
            """)
        t.start()
        #expect(await eventually { self.readyCount == 1 })
        let first = PreparedText(end: 640_000, text: "Bir iki.")
        var ends: [PreparedText?] = []
        t.prepare(wav, from: 320_000) { ends.append(try? $0.get()) }
        t.prepare(wav, from: 320_000) { ends.append(try? $0.get()) }  // refused, one at a time
        #expect(await eventually { ends == [nil, first] })
        // A guess may be asked for meanwhile.
        var guess: Guess?
        t.prepare(wav, from: 640_000) { ends.append(try? $0.get()) }
        t.guess(wav, language: nil) { guess = try? $0.get() }
        #expect(await eventually { guess?.text == "bir" && ends.count == 2 })
        #expect(await eventually { ends == [nil, first, nil] })
        t.prepare(wav, from: 640_000) { ends.append(try? $0.get()) }
        #expect(await eventually { ends == [nil, first, nil, PreparedText(end: 0)] })
        #expect(crashCount == 0)
        t.stop()
    }

    @Test func crashInterruptsGuessAndFinalOnce() async throws {
        let t = try makeTranscriber("\(Self.ready); read a; read b; exit 9")
        t.start()
        #expect(await eventually { self.readyCount == 1 })
        var interruptions = 0
        t.guess(wav, language: nil) { if case .failure(TranscriptionError.interrupted) = $0 { interruptions += 1 } }
        t.transcribe(wav) { if case .failure(TranscriptionError.interrupted) = $0 { interruptions += 1 } }
        #expect(await eventually { self.crashCount == 1 })
        #expect(interruptions == 2)
        t.stop()
    }

    @Test func onlyAServerThatEndedWhileLoadingFailedToLoad() async throws {
        let t = try makeTranscriber(#"echo '{"error": "bad file"}'; exit 1"#)
        t.start()
        #expect(await eventually { self.crashCount == 1 })
        #expect(t.failedToLoad)

        let afterReady = try makeTranscriber("\(Self.ready); exit 1")
        afterReady.start()
        #expect(await eventually { self.crashCount == 2 })
        #expect(!afterReady.failedToLoad)

        let missing = folder.appending(path: "missing")
        let neverRan = SidecarTranscriber(
            model: "test/model", configuration: .init(python: missing, script: missing)
        )
        neverRan.onCrash = { self.crashCount += 1 }
        neverRan.start()
        #expect(await eventually { self.crashCount == 3 })
        #expect(!neverRan.failedToLoad)
    }

    @Test func startupErrorIsOneCrashWithItsReason() async throws {
        let t = try makeTranscriber(#"echo '{"error": "no such model"}'; exit 1"#)
        t.start()
        #expect(await eventually { self.crashCount == 1 })
        #expect(t.failureReason?.contains("no such model") == true)
        try await Task.sleep(for: .milliseconds(700))
        #expect(crashCount == 1)
    }

    @Test func exitBeforeReadyIsACrash() async throws {
        let t = try makeTranscriber("exit 3")
        t.start()
        #expect(await eventually { self.crashCount == 1 })
        #expect(t.failureReason?.contains("3") == true)
    }

    @Test func missingEnvironmentNamesTheInstallScript() async throws {
        let t = SidecarTranscriber(
            model: "m", configuration: .init(python: folder.appending(path: "none"), script: wav)
        )
        t.onCrash = { self.crashCount += 1 }
        t.start()
        #expect(crashCount == 0)  // never from inside start()
        #expect(await eventually { self.crashCount == 1 })
        #expect(t.failureReason?.contains("scripts/install_sidecar.sh") == true)
    }

    @Test func missingScriptIsACrash() async throws {
        let t = SidecarTranscriber(
            model: "m",
            configuration: .init(python: URL(filePath: "/bin/bash"), script: folder.appending(path: "none"))
        )
        t.onCrash = { self.crashCount += 1 }
        t.start()
        #expect(await eventually { self.crashCount == 1 })
    }

    /// Not a damaged model: downloading that again would not help.
    @Test func missingVoiceDetectorIsNamedAndNothingIsStarted() async throws {
        let script = folder.appending(path: "server.sh")
        try Data(Self.ready.utf8).write(to: script)
        let t = SidecarTranscriber(model: "m", configuration: .init(python: URL(filePath: "/bin/bash"), script: script))
        t.onCrash = { self.crashCount += 1 }
        t.start()
        #expect(await eventually { self.crashCount == 1 })
        #expect(t.failureReason?.contains("silero_vad_16k.safetensors") == true)
        #expect(!t.failedToLoad)
    }

    /// The same if it is there but damaged, which only the server notices.
    @Test func damagedVoiceDetectorIsNoDamagedModel() async throws {
        let script = folder.appending(path: "server.sh")
        try Data(#"echo '{"error": "ValueError: silero_vad_16k.safetensors is damaged"}'; exit 1"#.utf8).write(to: script)
        try Data().write(to: folder.appending(path: "silero_vad_16k.safetensors"))
        let python = folder.appending(path: "python")
        try Data("#!/bin/bash\nexec /bin/bash \"$3\"\n".utf8).write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        let t = SidecarTranscriber(model: "m", configuration: .init(python: python, script: script))
        t.onCrash = { self.crashCount += 1 }
        t.start()
        #expect(await eventually { self.crashCount == 1 })
        #expect(t.failureReason?.contains("silero_vad_16k.safetensors") == true)
        #expect(!t.failedToLoad)
    }

    @Test func crashDuringRequestInterruptsItBeforeReporting() async throws {
        let t = try makeTranscriber("\(Self.ready); read line; exit 9")
        t.start()
        #expect(await eventually { self.readyCount == 1 })
        var interrupted = false
        t.transcribe(wav) { result in
            if case .failure(TranscriptionError.interrupted) = result { interrupted = self.crashCount == 0 }
        }
        #expect(await eventually { self.crashCount == 1 })
        #expect(interrupted)
    }

    @Test func timeoutsKillTheServerAndReportACrash() async throws {
        let silent = try makeTranscriber("exec sleep 60", readyTimeout: 0.3)
        silent.start()
        let pid = try #require(silent.processIdentifier)
        #expect(await eventually { self.crashCount == 1 })
        #expect(await eventually { kill(pid, 0) != 0 })

        let stuck = try makeTranscriber("\(Self.ready); exec sleep 60", replyTimeout: 0.3)
        stuck.start()
        #expect(await eventually { self.readyCount == 1 })
        stuck.transcribe(wav) { _ in }
        #expect(await eventually { self.crashCount == 2 })
    }

    @Test func deliberateRestartAndStopAreNotCrashes() async throws {
        let t = try makeTranscriber("\(Self.ready); cat >/dev/null")
        t.start()
        #expect(await eventually { self.readyCount == 1 })
        let first = try #require(t.processIdentifier)
        var interruptions = 0
        t.transcribe(wav) { _ in interruptions += 1 }
        t.start()
        #expect(interruptions == 1)
        #expect(await eventually { self.readyCount == 2 })
        let second = try #require(t.processIdentifier)
        t.stop()
        // Killed and reaped: no zombie is left either.
        #expect(await eventually { kill(first, 0) != 0 && kill(second, 0) != 0 })
        try await Task.sleep(for: .milliseconds(600))
        #expect(crashCount == 0)
    }

    /// As after a rest: the loading takes longer than any reply may.
    @Test func theTimeForAReplyBeginsOnceTheServerIsReady() async throws {
        let t = try makeTranscriber("""
            sleep 0.8; \(Self.ready); read line; echo '{"id": 1, "text": "bir", "lang": "tr", "ms": 5}'; cat >/dev/null
            """, replyTimeout: 0.5)
        var text: String?
        t.onReady = { t.transcribe(self.wav) { text = try? $0.get() } }
        t.start()
        #expect(await eventually { text == "bir" })
        t.stop()
        try await Task.sleep(for: .milliseconds(600))
        #expect(crashCount == 0 && t.failureReason == nil)
    }

    @Test func sendingToADeadServerDoesNotEndTheApp() async throws {
        let t = try makeTranscriber("exec 0<&-; \(Self.ready); sleep 0.5")
        t.start()
        #expect(await eventually { self.readyCount == 1 })
        t.transcribe(wav) { _ in }
        #expect(await eventually { self.crashCount == 1 })
    }
}
