import Foundation

/// The files of one model at one revision, checked by size and hash.
struct ModelDownload {
    struct File {
        let name: String
        let size: Int64
        let sha256: String
    }

    let repository: String
    let revision: String
    let files: [File]
    var server = URL(string: "https://huggingface.co")!

    var size: Int64 { files.reduce(0) { $0 + $1.size } }

    func url(of file: File) -> URL {
        server.appending(path: "\(repository)/resolve/\(revision)/\(file.name)")
    }

    static let turbo = ModelDownload(
        repository: WhisperModel.turbo.rawValue,
        revision: "a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb",
        files: [
            File(
                name: "config.json", size: 268,
                sha256: "b34fc29e4e11e0a25e812775dd67f4dd16fc2c8eb43d28ae25ff7d660ecb6379"
            ),
            File(
                name: "weights.safetensors", size: 1_613_977_612,
                sha256: "951ed3fc1203e6a62467abb2144a96ce7eafca8fa77e3704fdb8635ff3e7f8a6"
            ),
        ]
    )
}

enum DownloadProblem: Error, Equatable {
    case noConnection
    case server(status: Int)
    /// The answer is something else than the file.
    case notOurFile
    case damaged
    case noSpace(missing: Int64)
    case notWritable
}
