import AppKit
import GlobeDictateCore

/// Shown while the speech model is missing or damaged: what it is, and a button that downloads it.
/// Closing the window does not stop a download.
@MainActor
final class ModelWindow: NSObject, NSWindowDelegate {
    enum Purpose {
        case firstDownload
        /// The model could not be loaded: check its files and replace the damaged ones.
        case repair
    }

    /// The model is there; the window has closed itself.
    var onFinished: () -> Void = {}

    var isVisible: Bool { window?.isVisible == true }

    let statusLabel = NSTextField(wrappingLabelWithString: "")
    let startButton = NSButton(title: "", target: nil, action: nil)
    let cancelButton = NSButton(title: Text.modelCancel(), target: nil, action: nil)
    let heading = NSTextField(labelWithString: "")
    let text = NSTextField(wrappingLabelWithString: "")
    private(set) var window: NSWindow?
    private var purpose = Purpose.firstDownload

    private let downloader: ModelDownloader
    private let progress = NSProgressIndicator()
    private var focus = FocusLoan()

    init(downloader: ModelDownloader) {
        self.downloader = downloader
        super.init()
        downloader.onChange = { [weak self] in self?.downloaderChanged() }
    }

    func show(_ purpose: Purpose = .firstDownload) {
        self.purpose = purpose
        refresh()
        let window = window ?? makeWindow()
        self.window = window
        focus.take(for: window)
    }

    func close() {
        window?.close()
    }

    var isDownloading: Bool { downloader.isRunning }

    func closeIfIdle() {
        if !isDownloading { close() }
    }

    func windowWillClose(_ notification: Notification) {
        focus.giveBack()
    }

    private func downloaderChanged() {
        refresh()
        if downloader.state == .finished {
            close()
            onFinished()
        }
    }

    // MARK: - Contents

    private func refresh() {
        let size = Self.format(downloader.model.size)
        switch purpose {
        case .firstDownload:
            heading.stringValue = Text.modelFirstHeading()
            text.stringValue = Text.modelFirstBody(size)
        case .repair:
            heading.stringValue = Text.modelRepairHeading()
            text.stringValue = Text.modelRepairBody(size)
        }

        let received = downloader.received
        // Whatever is on disk counts as nothing until a repair has checked it.
        let hasPart = received > 0 && !(purpose == .repair && received == downloader.model.size)
        progress.doubleValue = Double(received) / Double(downloader.model.size)
        progress.isHidden = !hasPart && !downloader.isRunning
        cancelButton.isEnabled = downloader.isRunning
        startButton.isEnabled = !downloader.isRunning
        statusLabel.textColor = .secondaryLabelColor
        startButton.title = hasPart ? Text.modelResume() : purpose == .repair ? Text.modelRepair() : Text.modelDownload()

        let amount = "\(Self.format(received)) / \(size)"
        switch downloader.state {
        case .idle:
            statusLabel.stringValue = hasPart ? Text.modelPartial(amount) : ""
        case .downloading:
            statusLabel.stringValue = Text.modelDownloading(amount)
        case .checking:
            statusLabel.stringValue = Text.modelChecking()
        case .failed(let problem):
            statusLabel.textColor = .systemRed
            statusLabel.stringValue = Self.explain(problem)
            startButton.title = Text.modelRetry()
        case .finished:
            statusLabel.stringValue = ""
        }
    }

    static func explain(_ problem: DownloadProblem) -> String {
        switch problem {
        case .noConnection:
            Text.problemNoConnection()
        case .server(let status):
            Text.problemServer(Int32(status))
        case .notOurFile:
            Text.problemNotOurFile()
        case .damaged:
            Text.problemDamaged()
        case .noSpace(let missing):
            Text.problemNoSpace(format(missing))
        case .notWritable:
            Text.problemNotWritable()
        }
    }

    static func format(_ bytes: Int64, locale: Locale = Localization.locale()) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    private func makeWindow() -> NSWindow {
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        startButton.target = self
        startButton.action = #selector(start)
        startButton.keyEquivalent = "\r"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)

        let buttons = NSStackView()
        buttons.setViews([cancelButton, startButton], in: .trailing)
        let stack = NSStackView(views: [heading, text, progress, statusLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        // The window keeps its size while the texts change.
        stack.detachesHiddenViews = false
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 460),
            progress.widthAnchor.constraint(equalToConstant: 420),
            statusLabel.widthAnchor.constraint(equalToConstant: 420),
            text.heightAnchor.constraint(equalToConstant: 96),
            statusLabel.heightAnchor.constraint(equalToConstant: 34),
            buttons.widthAnchor.constraint(equalToConstant: 420),
        ])

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "Globe Dictate"
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    @objc private func start() { downloader.start(repairing: purpose == .repair) }
    @objc private func cancel() { downloader.cancel() }
}
