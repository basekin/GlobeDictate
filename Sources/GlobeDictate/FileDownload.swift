import Foundation
import GlobeDictateCore

/// Fetches the rest of one file into `part`. What has arrived stays there if it is interrupted.
final class FileDownload: NSObject, URLSessionDataDelegate {
    private let url: URL
    private let size: Int64
    private let part: URL
    private let onProgress: () -> Void

    // Used on the session's serial queue only, once it runs.
    private var have: Int64 = 0
    private var handle: FileHandle?
    private var outcome: Outcome?
    private var continuation: CheckedContinuation<Outcome, Never>?

    private enum Outcome {
        case complete, startOver, cancelled, failed(DownloadProblem)
    }

    /// `onProgress` is called on a background queue whenever more bytes are on disk.
    init(url: URL, size: Int64, part: URL, onProgress: @escaping () -> Void) {
        self.url = url
        self.size = size
        self.part = part
        self.onProgress = onProgress
    }

    /// Throws `DownloadProblem` or `CancellationError`.
    func run() async throws {
        var outcome = await request()
        if case .startOver = outcome {
            try? FileManager.default.removeItem(at: part)
            outcome = await request()
        }
        switch outcome {
        case .complete: return
        case .cancelled: throw CancellationError()
        case .failed(let problem): throw problem
        case .startOver: throw DownloadProblem.damaged
        }
    }

    private func request() async -> Outcome {
        guard let handle = openPart() else { return .failed(.notWritable) }
        defer { try? handle.close() }
        self.handle = handle
        outcome = nil
        if have == size { return .complete }
        if have > size { return .startOver }

        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range = ResumedDownload.range(have: have) { request.setValue(range, forHTTPHeaderField: "Range") }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func openPart() -> FileHandle? {
        let files = FileManager.default
        if !files.fileExists(atPath: part.path) { files.createFile(atPath: part.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: part), let end = try? handle.seekToEnd() else { return nil }
        have = Int64(end)
        return handle
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let http = response as? HTTPURLResponse
        let answer = ResumedDownload(
            status: http?.statusCode ?? 0, contentRange: http?.value(forHTTPHeaderField: "Content-Range"),
            contentLength: response.expectedContentLength < 0 ? nil : response.expectedContentLength,
            have: have, size: size
        )
        switch answer {
        case .write(let offset):
            do {
                try handle?.truncate(atOffset: UInt64(offset))
                have = offset
                completionHandler(.allow)
            } catch {
                outcome = .failed(.notWritable)
                completionHandler(.cancel)
            }
        case .startOver:
            outcome = .startOver
            completionHandler(.cancel)
        case .refused(let status):
            outcome = .failed(.server(status: status))
            completionHandler(.cancel)
        case .notOurFile:
            outcome = .failed(.notOurFile)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard outcome == nil else { return }
        guard have + Int64(data.count) <= size else {
            try? handle?.truncate(atOffset: 0)
            outcome = .failed(.notOurFile)
            dataTask.cancel()
            return
        }
        do {
            try handle?.write(contentsOf: data)
        } catch {
            outcome = .failed(Self.isDiskFull(error) ? .noSpace(missing: size - have) : .notWritable)
            dataTask.cancel()
            return
        }
        have += Int64(data.count)
        onProgress()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result = outcome ?? {
            if (error as? URLError)?.code == .cancelled { return .cancelled }
            return error == nil && have == size ? .complete : .failed(.noConnection)
        }()
        continuation?.resume(returning: result)
        continuation = nil
    }

    private static func isDiskFull(_ error: Error) -> Bool {
        let error = error as NSError
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        return [error, underlying].contains { error in
            error?.domain == NSPOSIXErrorDomain && error?.code == Int(ENOSPC)
                || error?.domain == NSCocoaErrorDomain && error?.code == NSFileWriteOutOfSpaceError
        }
    }
}
