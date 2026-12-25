import AppKit
import CryptoKit
import Foundation
import Testing
@testable import GlobeDictate
import GlobeDictateCore

/// Downloads small files from a server on this Mac into a temporary cache.
@MainActor
@Suite(.serialized)
final class ModelDownloaderTests {
    private static let config = Data(#"{"n_mels": 128}"#.utf8)
    private static let weights = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7 ^ $0 >> 8) })

    private let cache: URL
    private let server: LocalFileServer
    private var space: Int64 = 10_000_000_000

    init() throws {
        cache = FileManager.default.temporaryDirectory.appending(path: "download-tests-\(UUID().uuidString)")
        server = try LocalFileServer(files: ["config.json": Self.config, "weights.safetensors": Self.weights])
        _ = NSApplication.shared
    }

    deinit {
        server.stop()
        try? FileManager.default.removeItem(at: cache)
    }

    private func makeDownloader() async -> ModelDownloader {
        func file(_ name: String, _ data: Data) -> ModelDownload.File {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return .init(name: name, size: Int64(data.count), sha256: hash)
        }
        let model = ModelDownload(
            repository: WhisperModel.turbo.rawValue, revision: "abc123",
            files: [file("config.json", Self.config), file("weights.safetensors", Self.weights)],
            server: address == nil ? await startServer() : address!
        )
        return ModelDownloader(model: model, cache: cache, availableSpace: { _ in self.space })
    }

    private var address: URL?

    private func startServer() async -> URL {
        let url = await server.start()
        address = url
        return url
    }

    private func finish(_ downloader: ModelDownloader, repairing: Bool = false) async -> ModelDownloader.State {
        downloader.start(repairing: repairing)
        _ = await eventually { !downloader.isRunning }
        return downloader.state
    }

    private var snapshot: URL {
        cache.appending(path: "models--mlx-community--whisper-large-v3-turbo/snapshots/abc123")
    }

    private func content(_ name: String) -> Data? { try? Data(contentsOf: snapshot.appending(path: name)) }

    private var part: URL { snapshot.appending(path: "weights.safetensors.part") }

    private func expectInstalled() {
        #expect(content("weights.safetensors") == Self.weights)
        #expect(content("config.json") == Self.config)
        #expect(!FileManager.default.fileExists(atPath: part.path))
        #expect(WhisperModel.turbo.folder(inCache: cache)?.lastPathComponent == "abc123")
    }

    @Test func downloadsIntoTheCache() async {
        let downloader = await makeDownloader()
        #expect(WhisperModel.turbo.folder(inCache: cache) == nil)
        #expect(server.requests.isEmpty)
        #expect(await finish(downloader) == .finished)
        expectInstalled()
        #expect(downloader.received == downloader.model.size)
        #expect(server.requests.map(\.path) == [
            "/mlx-community/whisper-large-v3-turbo/resolve/abc123/config.json",
            "/mlx-community/whisper-large-v3-turbo/resolve/abc123/weights.safetensors",
        ])
    }

    @Test func resumesAfterALostConnectionEvenInANewLaunch() async {
        let first = await makeDownloader()
        server.behave(.normal, .breakOff(after: 100_000))
        #expect(await finish(first) == .failed(.noConnection))
        #expect(WhisperModel.turbo.folder(inCache: cache) == nil)

        let second = await makeDownloader()
        #expect(second.received == Int64(Self.config.count + 100_000))
        #expect(await finish(second) == .finished)
        #expect(server.requests.last?.range == "bytes=100000-")
        #expect(server.requests.count == 3)
        expectInstalled()
    }

    @Test func cancelKeepsThePart() async {
        let downloader = await makeDownloader()
        server.behave(.normal, .stall(after: 50_000))
        downloader.start()
        #expect(await eventually { downloader.received == Int64(Self.config.count + 50_000) })
        downloader.cancel()
        #expect(await eventually { !downloader.isRunning })
        #expect(downloader.state == .idle)
        #expect(await finish(downloader) == .finished)
        #expect(server.requests.last?.range == "bytes=50000-")
        expectInstalled()
    }

    @Test func serverWithoutRangesStartsFromTheBeginning() async {
        let downloader = await makeDownloader()
        server.behave(.normal, .breakOff(after: 1_000), .ignoreRanges)
        #expect(await finish(downloader) == .failed(.noConnection))
        #expect(await finish(downloader) == .finished)
        expectInstalled()
    }

    @Test func wrongContentIsNeverInstalled() async {
        let downloader = await makeDownloader()
        var wrong = Self.weights
        wrong[5] ^= 1
        server.replace("weights.safetensors", with: wrong)
        #expect(await finish(downloader) == .failed(.damaged))
        #expect(WhisperModel.turbo.folder(inCache: cache) == nil)
        #expect(!FileManager.default.fileExists(atPath: part.path))

        server.replace("weights.safetensors", with: Self.weights)
        #expect(await finish(downloader) == .finished)
        expectInstalled()
    }

    @Test func aLoginPageDoesNotCostThePart() async {
        let downloader = await makeDownloader()
        server.behave(.normal, .breakOff(after: 100_000), .loginPage, .normal)
        #expect(await finish(downloader) == .failed(.noConnection))
        #expect(await finish(downloader) == .failed(.notOurFile))
        #expect(downloader.received == Int64(Self.config.count + 100_000))
        #expect(await finish(downloader) == .finished)
        #expect(server.requests.last?.range == "bytes=100000-")
        expectInstalled()
    }

    @Test func tooMuchContentIsStopped() async {
        let downloader = await makeDownloader()
        server.behave(.normal, .endless)
        #expect(await finish(downloader) == .failed(.notOurFile))
        #expect(downloader.received == Int64(Self.config.count))
        #expect(await finish(downloader) == .finished)
        expectInstalled()
    }

    @Test func aPartTheServerCannotContinueIsFetchedAnew() async throws {
        let downloader = await makeDownloader()
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        // The file on the server is shorter than the part: 416 first, then the whole file, which is
        // not the right one either.
        server.replace("weights.safetensors", with: Data(count: 1_000))
        try Data(count: 2_000).write(to: part)
        #expect(await finish(downloader) == .failed(.notOurFile))
        #expect(server.requests.suffix(2).map(\.range) == ["bytes=2000-", nil])

        server.replace("weights.safetensors", with: Self.weights)
        try Data(count: Self.weights.count + 1).write(to: part)
        #expect(await finish(downloader) == .finished)
        #expect(server.requests.last?.range == nil)
        expectInstalled()
    }

    @Test func cancelWhileCheckingKeepsThePart() async {
        let downloader = await makeDownloader()
        server.behave(.normal, .breakOff(after: 299_999))
        #expect(await finish(downloader) == .failed(.noConnection))
        var wasCancelled = false
        downloader.onChange = {
            guard downloader.state == .checking, !wasCancelled else { return }
            wasCancelled = true
            downloader.cancel()
        }
        #expect(await finish(downloader) == .idle)
        #expect(wasCancelled)
        #expect(downloader.received == downloader.model.size)
        #expect(WhisperModel.turbo.folder(inCache: cache) == nil)
        let count = server.requests.count
        #expect(await finish(downloader) == .finished)
        #expect(server.requests.count == count)
        expectInstalled()
    }

    // MARK: - Repair

    @Test func repairReplacesOnlyWhatIsDamagedAndDeletesNothing() async throws {
        #expect(await finish(makeDownloader()) == .finished)
        // As Hugging Face stores it: a link to a file elsewhere in the cache.
        let weights = snapshot.appending(path: "weights.safetensors")
        let blob = cache.appending(path: "blob")
        var damaged = Self.weights
        damaged[100_000] ^= 1
        try damaged.write(to: blob)
        try FileManager.default.removeItem(at: weights)
        try FileManager.default.createSymbolicLink(at: weights, withDestinationURL: blob)
        let count = server.requests.count

        let downloader = await makeDownloader()
        #expect(await finish(downloader) == .finished)
        #expect(server.requests.count == count)
        #expect(await finish(downloader, repairing: true) == .finished)
        #expect(server.requests.count == count + 1)
        expectInstalled()
        #expect(try Data(contentsOf: blob) == damaged)
        #expect(content("weights.safetensors.damaged") == damaged)
    }

    @Test func repairOfAGoodModelUsesNoNetwork() async {
        let downloader = await makeDownloader()
        #expect(await finish(downloader) == .finished)
        let count = server.requests.count
        #expect(await finish(downloader, repairing: true) == .finished)
        #expect(server.requests.count == count)
        expectInstalled()
    }

    /// The published model. A change here is a new model and needs a new check of its files.
    @Test func turboIsPinned() {
        let model = ModelDownload.turbo
        #expect(model.files.map { model.url(of: $0).absoluteString } == [
            "https://huggingface.co/mlx-community/whisper-large-v3-turbo/resolve/a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb/config.json",
            "https://huggingface.co/mlx-community/whisper-large-v3-turbo/resolve/a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb/weights.safetensors",
        ])
        #expect(model.files.map(\.size) == [268, 1_613_977_612])
        #expect(model.files.map(\.sha256) == [
            "b34fc29e4e11e0a25e812775dd67f4dd16fc2c8eb43d28ae25ff7d660ecb6379",
            "951ed3fc1203e6a62467abb2144a96ce7eafca8fa77e3704fdb8635ff3e7f8a6",
        ])
        #expect(ModelWindow.format(model.size, locale: Locale(identifier: "en")) == "1.61 GB"
            && ModelWindow.format(model.size, locale: Locale(identifier: "tr")) == "1,61 GB")
    }

    @Test func serverErrorIsReported() async {
        let downloader = await makeDownloader()
        server.behave(.status(503))
        #expect(await finish(downloader) == .failed(.server(status: 503)))
    }

    @Test func nothingIsRequestedWithoutDiskSpace() async {
        let downloader = await makeDownloader()
        space = 500_000_000
        #expect(await finish(downloader) == .failed(.noSpace(missing: downloader.model.size)))
        #expect(server.requests.isEmpty)
    }

    @Test func danglingLinkIsReplacedAndTheMainRevisionKept() async throws {
        let refs = cache.appending(path: "models--mlx-community--whisper-large-v3-turbo/refs")
        for folder in [snapshot, refs] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(
            at: snapshot.appending(path: "weights.safetensors"), withDestinationURL: cache.appending(path: "gone")
        )
        try Data("other".utf8).write(to: refs.appending(path: "main"))
        #expect(await finish(makeDownloader()) == .finished)
        expectInstalled()
        #expect(try String(contentsOf: refs.appending(path: "main"), encoding: .utf8) == "other")
    }

    // MARK: - Window

    @Test func windowLeadsThroughFailureToTheEnd() async throws {
        let downloader = await makeDownloader()
        let window = ModelWindow(downloader: downloader)
        var finishedCount = 0
        window.onFinished = { finishedCount += 1 }
        window.show()
        #expect(window.isVisible)
        #expect(server.requests.isEmpty)
        #expect(window.startButton.title == Text.modelDownload())
        try await savePreview(of: window, "idle")

        server.behave(.normal, .breakOff(after: 120_000))
        click(window.startButton)
        #expect(window.cancelButton.isEnabled)
        #expect(await eventually { window.startButton.title == Text.modelRetry() })
        try await savePreview(of: window, "failed")

        server.behave(.stall(after: 60_000))
        click(window.startButton)
        #expect(await eventually { downloader.received == Int64(Self.config.count + 180_000) })
        try await savePreview(of: window, "downloading")
        click(window.cancelButton)
        #expect(await eventually { window.startButton.isEnabled })
        #expect(window.startButton.title == Text.modelResume())

        click(window.startButton)
        #expect(await eventually { finishedCount == 1 })
        #expect(!window.isVisible)
    }

    @Test func windowOffersARepair() async throws {
        #expect(await finish(makeDownloader()) == .finished)
        let count = server.requests.count
        let window = ModelWindow(downloader: await makeDownloader())
        var finishedCount = 0
        window.onFinished = { finishedCount += 1 }
        window.show(.repair)
        #expect(window.heading.stringValue == Text.modelRepairHeading())
        #expect(window.startButton.title == Text.modelRepair())
        try await savePreview(of: window, "repair")
        click(window.startButton)
        #expect(await eventually { finishedCount == 1 })
        #expect(!window.isVisible)
        #expect(server.requests.count == count)
    }

    /// Not `performClick`: it stops the main run loop, which quietly ends the whole test run.
    private func click(_ button: NSButton) {
        #expect(button.isEnabled)
        button.sendAction(button.action, to: button.target)
    }

    /// Only if asked for: `MODEL_WINDOW_PREVIEWS=<folder> swift test --filter ModelDownloader`.
    private func savePreview(of window: ModelWindow, _ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["MODEL_WINDOW_PREVIEWS"],
              let view = window.window?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        // The bar moves to its place slowly.
        try await Task.sleep(for: .seconds(1))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
    }
}
