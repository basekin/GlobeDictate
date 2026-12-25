import Foundation

/// The models offered in the menu, used from the Hugging Face cache. Only the default one can be
/// downloaded by the app, see `ModelDownload.turbo`.
enum WhisperModel: String, CaseIterable {
    case turbo = "mlx-community/whisper-large-v3-turbo"
    case large = "mlx-community/whisper-large-v3-mlx"

    private static let defaultsKey = "model"

    var title: String {
        switch self {
        case .turbo: "large-v3-turbo"
        case .large: "large-v3"
        }
    }

    var isDownloaded: Bool { folder != nil }

    /// The snapshot in the Hugging Face cache that has everything the server loads. If there are
    /// several, the revision the app downloads comes first, as that one can be repaired.
    var folder: URL? { folder(inCache: Self.cache) }

    func folder(inCache cache: URL) -> URL? {
        let repository = Self.repositoryFolder(rawValue, inCache: cache)
        let snapshots = repository.appending(path: "snapshots", directoryHint: .isDirectory)
        let files = FileManager.default
        let main = (try? String(contentsOf: repository.appending(path: "refs/main"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let others = ((try? files.contentsOfDirectory(atPath: snapshots.path)) ?? []).sorted()
        let ours = self == .turbo ? ModelDownload.turbo.revision : nil
        return ([ours, main].compactMap { $0 } + others).lazy
            .filter { !$0.isEmpty }
            .map { snapshots.appending(path: $0, directoryHint: .isDirectory) }
            .first { snapshot in
                func has(_ name: String) -> Bool { files.fileExists(atPath: snapshot.appending(path: name).path) }
                return has("config.json") && (has("weights.safetensors") || has("weights.npz"))
            }
    }

    /// Where Hugging Face tools keep models, also the ones the user downloaded with other apps.
    static var cache: URL {
        if let path = ProcessInfo.processInfo.environment["HF_HUB_CACHE"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return URL.homeDirectory.appending(path: ".cache/huggingface/hub", directoryHint: .isDirectory)
    }

    static func repositoryFolder(_ repository: String, inCache cache: URL) -> URL {
        cache.appending(
            path: "models--\(repository.replacingOccurrences(of: "/", with: "--"))", directoryHint: .isDirectory
        )
    }

    /// The user's choice, or the default if that model is not (or no longer) downloaded.
    static var selected: WhisperModel {
        get {
            let saved = UserDefaults.standard.string(forKey: defaultsKey).flatMap(WhisperModel.init)
            return saved.flatMap { $0.isDownloaded ? $0 : nil } ?? .turbo
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}
