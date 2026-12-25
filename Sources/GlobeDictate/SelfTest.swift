import Foundation

/// `GlobeDictate --selftest <wav>`: transcribes one file with the real sidecar, prints the text
/// and exits. Checks a packaged app without a microphone or permissions.
enum SelfTest {
    static func run(_ wav: URL) -> Never {
        let transcriber = SidecarTranscriber(model: WhisperModel.selected.rawValue)
        let started = ContinuousClock.now

        func finish(_ message: String, status: Int32) -> Never {
            transcriber.stop()
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(status)
        }

        transcriber.onCrash = { finish("error: \(transcriber.failureReason ?? "crashed")", status: 1) }
        transcriber.onReady = {
            let sent = ContinuousClock.now
            transcriber.transcribe(wav) { result in
                guard case .success(let text) = result else {
                    finish("error: transcription failed", status: 1)
                }
                print(text)
                finish("ready after \(sent - started), transcribed in \(ContinuousClock.now - sent)", status: 0)
            }
        }
        transcriber.start()
        RunLoop.main.run()
        fatalError("the main run loop ended")
    }
}
