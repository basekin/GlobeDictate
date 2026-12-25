import Foundation
import Testing
@testable import GlobeDictate

@Suite final class SidecarRuntimeTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "runtime-tests-\(UUID().uuidString)")

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private func make(_ path: String, _ text: String = "", permissions: Int = 0o644) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
    }

    @Test func bundledPythonComesBeforeTheEnvironment() throws {
        let resources = folder.appending(path: "Resources")
        func python() -> String { SidecarRuntime.python(resources: resources, support: folder).path }
        let environment = folder.appending(path: "GlobeDictate/venv/bin/python").path
        #expect(python() == environment)
        try make("Resources/python/bin/python3.13", permissions: 0o755)
        #expect(python() == resources.appending(path: "python/bin/python3.13").path)
    }

    @Test func incompletePythonIsNotUsed() throws {
        let resources = folder.appending(path: "Resources")
        try make("Resources/python/bin/python3.13", permissions: 0o644)
        #expect(SidecarRuntime.python(resources: resources, support: folder).path.hasSuffix("venv/bin/python"))
    }

    @Test func adviceFitsTheKindOfApp() {
        #expect(!SidecarRuntime.missingPythonReason(isDownloadedApp: true).contains("scripts/"))
        #expect(SidecarRuntime.missingPythonReason(isDownloadedApp: false).contains("scripts/install_sidecar.sh"))
    }

    @Test func serverGetsTheFolderOrElseTheName() throws {
        let name = WhisperModel.turbo.rawValue
        #expect(SidecarRuntime.location(of: name, cache: folder) == name)
        #expect(SidecarRuntime.location(of: "test/model", cache: folder) == "test/model")
        let snapshot = "models--mlx-community--whisper-large-v3-turbo/snapshots/a"
        for file in ["config.json", "weights.safetensors"] { try make("\(snapshot)/\(file)") }
        #expect(SidecarRuntime.location(of: name, cache: folder) == folder.appending(path: snapshot).path)
    }

    @Test func modelFolderNeedsAllFilesAndPrefersMain() throws {
        let repository = "models--mlx-community--whisper-large-v3-turbo"
        func found() -> String? { WhisperModel.turbo.folder(inCache: folder)?.lastPathComponent }
        #expect(found() == nil)
        try make("\(repository)/snapshots/a/config.json")
        #expect(found() == nil)
        try make("\(repository)/snapshots/a/weights.npz")
        #expect(found() == "a")
        for name in ["config.json", "weights.safetensors"] { try make("\(repository)/snapshots/b/\(name)") }
        try make("\(repository)/refs/main", "b\n")
        #expect(found() == "b")
        // `main` was updated, but its files were never downloaded.
        try make("\(repository)/refs/main", "c")
        #expect(found() == "a")
        // The one the app can repair wins.
        let ours = ModelDownload.turbo.revision
        for name in ["config.json", "weights.safetensors"] { try make("\(repository)/snapshots/\(ours)/\(name)") }
        try make("\(repository)/refs/main", "b")
        #expect(found() == ours)
    }
}
