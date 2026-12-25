import Foundation
import GlobeDictateCore

/// The WAV files handed to the sidecar. Each lives only until it is transcribed.
enum TemporaryRecordings {
    private static let folder = FileManager.default.temporaryDirectory
        .appending(path: AppFolder.name, directoryHint: .isDirectory)

    /// Leaves no file behind if it throws. `writeWAV` is replaced in tests.
    static func write(
        _ samples: [Float],
        writeWAV: ([Float], Int, URL) throws -> Void = { try WAVWriter.write(samples: $0, sampleRate: $1, to: $2) }
    ) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(UUID().uuidString).wav", directoryHint: .notDirectory)
        do {
            try writeWAV(samples, 16_000, url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    static func delete(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Log.app.error("a temporary recording could not be deleted")
        }
    }

    static func deleteAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        files.filter { $0.pathExtension == "wav" }.forEach(delete)
    }
}
