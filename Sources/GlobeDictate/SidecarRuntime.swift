import Foundation
import GlobeDictateCore

/// Where the transcription server's Python and model are.
enum SidecarRuntime {
    /// The Python inside a downloaded app, or the environment made by scripts/install_sidecar.sh.
    static var python: URL {
        python(resources: Bundle.main.resourceURL ?? Bundle.main.bundleURL, support: .applicationSupportDirectory)
    }

    static func python(resources: URL, support: URL) -> URL {
        let bundled = resources.appending(path: "python/bin/python3.13", directoryHint: .notDirectory)
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        return support.appending(path: "GlobeDictate/venv/bin/python", directoryHint: .notDirectory)
    }

    static var missingPythonReason: String {
        missingPythonReason(isDownloadedApp: Bundle.main.object(forInfoDictionaryKey: "GlobeDictateHasOwnPython") != nil)
    }

    static func missingPythonReason(isDownloadedApp: Bool) -> String {
        isDownloadedApp
            ? Text.runtimeIncomplete()
            : Text.runtimeNoPython()
    }

    /// The model's folder, so that the server loads exactly the files found by the app. The name
    /// itself if it is not there; the server then explains what is missing.
    static func location(of model: String, cache: URL = WhisperModel.cache) -> String {
        WhisperModel(rawValue: model)?.folder(inCache: cache)?.path ?? model
    }
}
