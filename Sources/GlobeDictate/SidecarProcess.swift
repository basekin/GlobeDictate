import Foundation
import GlobeDictateCore

/// One child process: lines from its stdout, data to its stdin, its stderr sent to the log.
/// Callbacks arrive on the main thread, `onExit` after the last line.
final class SidecarProcess {
    var onLine: (String) -> Void = { _ in }
    var onExit: (_ status: Int32) -> Void = { _ in }

    /// If something else still holds stdout open after the exit, stop waiting for its end.
    private static let outputGrace = 0.5

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private var lines = LineSplitter()
    private var outputEnded = false
    private var exitStatus: Int32?
    private var exitReported = false

    var processIdentifier: Int32 { process.processIdentifier }

    func launch(_ executable: URL, arguments: [String]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["HF_HUB_OFFLINE": "1"]) { $1 }
        process.qualityOfService = .userInitiated
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // Writing to a dead process must be an error, not a SIGPIPE that ends the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            DispatchQueue.main.async { self?.exited(status) }
        }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { self?.received(data) }
        }
        var errorLines = LineSplitter()
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            errorLines.append(data).forEach(Self.log)
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    func send(_ data: Data) throws {
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    /// The server keeps no state worth saving, so it is killed outright; its memory is free at once.
    func kill() {
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
    }

    private func received(_ data: Data) {
        if data.isEmpty {
            outputEnded = true
            reportExit()
        } else {
            lines.append(data).forEach(onLine)
        }
    }

    private func exited(_ status: Int32) {
        exitStatus = status
        reportExit()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.outputGrace) { [weak self] in
            self?.outputEnded = true
            self?.reportExit()
        }
    }

    private func reportExit() {
        guard outputEnded, let exitStatus, !exitReported else { return }
        exitReported = true
        onExit(exitStatus)
    }

    /// Our server's own lines hold only timings and error types. Anything else, such as a library's
    /// traceback, could quote user data and stays private.
    private static func log(_ line: String) {
        if line.contains(":whisper_server:") {
            Log.sidecar.info("\(line, privacy: .public)")
        } else {
            Log.sidecar.debug("\(line, privacy: .private)")
        }
    }
}
