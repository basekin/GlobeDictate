import AppKit
import Foundation
import GlobeDictateCore
import Testing
@testable import GlobeDictate

private let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func strings(_ language: String, _ file: String = "Localizable") throws -> [String: String] {
    let url = repository.appending(path: "Resources/\(language).lproj/\(file).strings")
    return try #require(NSDictionary(contentsOf: url) as? [String: String])
}

/// The `%@` and `%d` of a text, in order.
private func placeholders(_ text: String) -> [String] {
    text.split(separator: "%", omittingEmptySubsequences: false).dropFirst().map { "%" + $0.prefix(1) }
}

struct LocalizationTableTests {
    @Test func bothLanguagesHaveTheKeysOfTheCode() throws {
        let keys = Set(Text.allCases.map(\.rawValue))
        #expect(Set(try strings("en").keys) == keys)
        #expect(Set(try strings("tr").keys) == keys)
    }

    @Test func placeholdersAreTheSameEverywhere() throws {
        let english = try strings("en"), turkish = try strings("tr")
        for text in Text.allCases {
            let expected = placeholders(text.english)
            #expect(placeholders(english[text.rawValue] ?? "") == expected, "en \(text.rawValue)")
            #expect(placeholders(turkish[text.rawValue] ?? "") == expected, "tr \(text.rawValue)")
            #expect(!(turkish[text.rawValue] ?? "").isEmpty)
        }
    }

    @Test func englishFolderIsTheEnglishOfTheCode() throws {
        let english = try strings("en")
        for text in Text.allCases { #expect(english[text.rawValue] == text.english, "\(text.rawValue)") }
    }

    @Test func infoPlistTextsExistInBothLanguages() throws {
        for language in ["en", "tr"] {
            let texts = try strings(language, "InfoPlist")
            #expect(texts["CFBundleDisplayName"] == "Globe Dictate")
            #expect(texts["NSMicrophoneUsageDescription"]?.isEmpty == false)
        }
        #expect(try strings("en", "InfoPlist") != strings("tr", "InfoPlist"))
    }

    @Test func noTurkishTextIsLeftInTheSources() throws {
        let turkish = Set("çğıöşüÇĞİÖŞÜ")
        // Letters that Turkish lower-casing is made of, not text for the user.
        let skipped: Set = ["LiveTypingPlan.swift"]
        var found: [String] = []
        let files = try #require(FileManager.default.enumerator(
            at: repository.appending(path: "Sources"), includingPropertiesForKeys: nil
        ))
        for case let file as URL in files where file.pathExtension == "swift" && !skipped.contains(file.lastPathComponent) {
            for (number, line) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n").enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                if !code.hasPrefix("//"), code.contains(where: turkish.contains) {
                    found.append("\(file.lastPathComponent):\(number + 1)")
                }
            }
        }
        #expect(found.isEmpty, "\(found)")
        let script = try String(contentsOf: repository.appending(path: "scripts/assemble_app.sh"), encoding: .utf8)
        #expect(!script.contains(where: turkish.contains))
    }
}

/// A bundle like the app's, with the language folders and nothing else.
private func makeBundle(languages: [String]) throws -> Bundle {
    let folder = FileManager.default.temporaryDirectory.appending(path: "localization-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for language in languages {
        try FileManager.default.copyItem(
            at: repository.appending(path: "Resources/\(language).lproj"), to: folder.appending(path: "\(language).lproj")
        )
    }
    guard let bundle = Bundle(path: folder.path) else { throw CocoaError(.fileNoSuchFile) }
    return bundle
}

struct LocalizationLookupTests {
    private func bundle(languages: [String]) throws -> Bundle { try makeBundle(languages: languages) }

    @Test func eachLanguageIsLookedUpInItsFolder() throws {
        let bundle = try bundle(languages: ["en", "tr"])
        #expect(Text.stateReady.render(["fn+M"], language: "en", bundle: bundle) == "Ready (hold fn+M and speak)")
        #expect(Text.stateReady.render(["fn+M"], language: "tr", bundle: bundle) == "Hazır (fn+M basılı tutup konuşun)")
        #expect(Text.stateError.render(["x"], language: "tr", bundle: bundle) == "Hata: x")
        #expect(Text.problemServer.render([Int32(503)], language: "en", bundle: bundle).contains("503"))
        let named = try #require(Bundle(path: bundle.bundlePath + "/tr.lproj"))
        #expect(named.localizedString(forKey: "menu.quit", value: nil, table: nil) == "Çık")
    }

    /// A code is looked up as it is, so nothing may be put between its digits.
    @Test func errorCodesHaveNoSeparators() throws {
        let bundle = try bundle(languages: ["en", "tr"])
        for language in ["en", "tr"] {
            for text in Text.allCases where text.english.contains("%d") {
                let arguments = placeholders(text.english).map { $0 == "%d" ? Int32(-19_878) : "x" as CVarArg }
                let shown = text.render(arguments, language: language, bundle: bundle)
                #expect(shown.contains("-19878"), "\(language): \(shown)")
            }
        }
    }

    @Test func overrideSelectsTheLanguage() throws {
        let bundle = try bundle(languages: ["en", "tr"])
        Localization.$languageOverride.withValue("tr") {
            #expect(Text.menuQuit(in: bundle) == "Çık")
            #expect(Text.settingsModelNotDownloaded("large-v3", in: bundle) == "large-v3 (indirilmedi)")
        }
        Localization.$languageOverride.withValue("en") {
            #expect(Text.menuQuit(in: bundle) == "Quit")
            #expect(Text.settingsModelNotDownloaded("large-v3", in: bundle) == "large-v3 (not downloaded)")
        }
    }

    @Test func fallsBackToEnglishNeverToTheKey() throws {
        let empty = try bundle(languages: [])
        let onlyTurkish = try bundle(languages: ["tr"])
        for language in ["en", "tr", "de"] {
            for text in Text.allCases {
                #expect(text.render([], language: language, bundle: empty) == text.english)
                #expect(text.render([], language: language, bundle: Bundle.main) == text.english)
            }
        }
        #expect(Text.menuQuit.render([], language: "en", bundle: onlyTurkish) == "Quit")
        #expect(Text.menuQuit.render([], language: "de", bundle: onlyTurkish) == "Quit")
        #expect(Text.menuQuit.render([], language: "tr", bundle: onlyTurkish) == "Çık")
        // A key that the folder does not have.
        let partial = try bundle(languages: ["tr"])
        let file = partial.bundleURL.appending(path: "tr.lproj/Localizable.strings")
        try "\"menu.quit\" = \"Çık\";\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(Text.menuRestart.render([], language: "tr", bundle: partial) == "Restart")
        // Unpackaged, whatever the Mac's language is.
        #expect(Localization.language(of: Bundle.main) == "en")
        #expect(Text.menuQuit() == "Quit")
    }

    /// Only with `ASSEMBLED_APP=<path of the .app made by assemble_app.sh>`.
    @Test func assembledAppHasBothLanguages() throws {
        guard let path = ProcessInfo.processInfo.environment["ASSEMBLED_APP"] else { return }
        let app = try #require(Bundle(path: path))
        #expect(Set(app.localizations).isSuperset(of: ["en", "tr"]))
        #expect(app.developmentLocalization == "en")
        #expect(Bundle.preferredLocalizations(from: app.localizations, forPreferences: ["tr-TR"]).first == "tr")
        #expect(Bundle.preferredLocalizations(from: app.localizations, forPreferences: ["en-US"]).first == "en")
        #expect(Bundle.preferredLocalizations(from: app.localizations, forPreferences: ["de-DE"]).first == "en")
        for text in Text.allCases {
            #expect(text.render([], language: "en", bundle: app) == text.english)
            #expect(text.render([], language: "tr", bundle: app) != text.english || ["settings.model"].contains(text.rawValue))
        }
        let plist = try #require(app.infoDictionary)
        #expect(plist["NSMicrophoneUsageDescription"] as? String == "Your speech is recorded with the microphone to turn it into text.")
        let turkish = try #require(Bundle(path: path + "/Contents/Resources/tr.lproj"))
        #expect(turkish.localizedString(forKey: "NSMicrophoneUsageDescription", value: nil, table: "InfoPlist") == "Konuşmanızı yazıya dökmek için mikrofon kullanılır.")
    }

    @MainActor @Test func sizesFollowTheLanguage() {
        #expect(ModelWindow.format(1_613_977_612, locale: Locale(identifier: "en")) == "1.61 GB")
        #expect(ModelWindow.format(1_613_977_612, locale: Locale(identifier: "tr")) == "1,61 GB")
        Localization.$languageOverride.withValue("tr") { #expect(ModelWindow.format(1_613_977_612) == "1,61 GB") }
        Localization.$languageOverride.withValue("en") { #expect(ModelWindow.format(1_613_977_612) == "1.61 GB") }
    }
}

/// Both languages in the real windows, offscreen: nothing may be cut off. With
/// `LOCALIZATION_PREVIEWS=<folder>` the windows are also saved as PNGs.
@MainActor
@Suite(.serialized)
struct LocalizationLayoutTests {
    init() { _ = NSApplication.shared }

    private let languages = ["en", "tr"]
    private static let both = try! makeBundle(languages: ["en", "tr"])

    /// Runs `body` with the app's texts in `language`.
    private func inLanguage<T>(_ language: String, _ body: () throws -> T) rethrows -> T {
        try Localization.$bundle.withValue(Self.both) {
            try Localization.$languageOverride.withValue(language, operation: body)
        }
    }

    /// What does not fit in its box, by name.
    private func clipped(in window: NSWindow) -> [String] {
        let content = window.contentView!
        window.layoutIfNeeded()
        content.layoutSubtreeIfNeeded()
        var problems: [String] = []
        func visit(_ view: NSView) {
            if !view.isHidden {
                if let field = view as? NSTextField, let cell = field.cell, !field.stringValue.isEmpty {
                    let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.frame.width, height: 10_000))
                    if needed.height > field.frame.height + 0.5 { problems.append("height of \"\(field.stringValue.prefix(40))\"") }
                    if !field.cell!.wraps, needed.width > field.frame.width + 0.5 { problems.append("width of \"\(field.stringValue)\"") }
                }
                if let button = view as? NSButton, button.intrinsicContentSize.width > button.frame.width + 0.5 {
                    problems.append("button \"\(button.title)\"")
                }
                if !content.bounds.insetBy(dx: -4, dy: -4).contains(view.convert(view.bounds, to: content)) {
                    problems.append("outside: \(type(of: view)) \((view as? NSTextField)?.stringValue.prefix(20) ?? "") \(view.convert(view.bounds, to: content)) in \(content.bounds)")
                }
            }
            // Not into the insides of a control.
            if !(view is NSControl) { view.subviews.forEach(visit) }
        }
        visit(content)
        return problems
    }

    private func save(_ window: NSWindow, _ name: String, _ language: String) {
        guard let folder = ProcessInfo.processInfo.environment["LOCALIZATION_PREVIEWS"],
              let view = window.contentView?.superview, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        window.appearance = NSAppearance(named: .aqua)
        window.displayIfNeeded()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(language).png"))
    }

    @Test func permissionsWindowFits() {
        for language in languages {
            inLanguage(language) {
                for granted in [false, true] {
                    let permissions = PermissionsWindow(isGranted: { _ in granted })
                    permissions.show()
                    defer { permissions.close() }
                    let window = NSApp.windows.first { $0.isVisible && $0.title == Text.permissionsTitle() }!
                    #expect(clipped(in: window).isEmpty, "\(language) granted \(granted): \(clipped(in: window))")
                    save(window, "permissions-\(granted ? "granted" : "missing")", language)
                }
            }
        }
    }

    @Test func shortcutWindowFits() throws {
        // The longest name there can be.
        let long = Shortcut(character: nil, code: 49, modifiers: [.fn, .control, .option, .shift, .command])
        for language in languages {
            try inLanguage(language) {
                for shortcut in [Shortcut.standard, long] {
                    let window = ShortcutWindow(.init(
                        shortcut: { shortcut }, use: { throw HotkeyError.failed($0, -9_878) },
                        beginCapture: { _ in }, endCapture: {}
                    ))
                    window.show()
                    defer { window.close() }
                    let nsWindow = try #require(window.window)
                    #expect(clipped(in: nsWindow).isEmpty, "\(language): \(clipped(in: nsWindow))")
                    save(nsWindow, "shortcut-\(shortcut == long ? "long" : "standard")", language)
                    window.toggleCapture()
                    #expect(clipped(in: nsWindow).isEmpty, "\(language) choosing: \(clipped(in: nsWindow))")
                    save(nsWindow, "shortcut-choosing", language)
                    window.pressed(40, .shift)
                    #expect(clipped(in: nsWindow).isEmpty, "\(language) not allowed: \(clipped(in: nsWindow))")
                    window.pressed(49, [.shift, .command])
                    #expect(clipped(in: nsWindow).isEmpty, "\(language) command: \(clipped(in: nsWindow))")
                    for error in [HotkeyError.inUse(long), .failed(long, -9_878), .noAccess(long)] {
                        window.hintLabel.stringValue = error.localizedDescription
                        #expect(clipped(in: nsWindow).isEmpty, "\(language) \(error): \(clipped(in: nsWindow))")
                    }
                }
            }
        }
    }

    @Test func settingsWindowFits() throws {
        for language in languages {
            try inLanguage(language) {
                // The defaults and the other end.
                for choices in [
                    SettingsWindow.Choices(), .init(
                        look: .light, typesLive: false, unfinishedText: .clipboard, correctionTime: .atTheEnd, modelRest: .never
                    ),
                ] {
                    let isStandard = choices == .init()
                    let window = SettingsWindow(.init(
                        waitingTextShortcut: { "fn+V" },
                        shortcut: { isStandard ? "fn+M" : Shortcut(
                            character: nil, code: 49, modifiers: [.fn, .control, .option, .shift, .command]
                        ).name() },
                        choices: { choices }, keep: { _ in }, model: { .turbo },
                        isDownloaded: { isStandard || $0 == .turbo }, launchesAtLogin: { isStandard },
                        isGranted: { _ in isStandard }
                    ))
                    window.updater = FakeUpdater()
                    window.show()
                    defer { window.close() }
                    let nsWindow = try #require(window.window)
                    for tab in SettingsWindow.Tab.allCases {
                        window.select(tab)
                        #expect(clipped(in: nsWindow).isEmpty, "\(language) \(tab): \(clipped(in: nsWindow))")
                        save(nsWindow, "settings-\(isStandard ? "standard" : "other")-\(tab)", language)
                    }
                }
            }
        }
    }

    @Test func modelWindowFits() throws {
        let cache = FileManager.default.temporaryDirectory.appending(path: "localization-cache-\(UUID().uuidString)")
        for language in languages {
            try inLanguage(language) {
                for purpose in [ModelWindow.Purpose.firstDownload, .repair] {
                    let window = ModelWindow(downloader: ModelDownloader(cache: cache))
                    window.show(purpose)
                    defer { window.close() }
                    let nsWindow = try #require(window.window)
                    #expect(clipped(in: nsWindow).isEmpty, "\(language) \(purpose): \(clipped(in: nsWindow))")
                    save(nsWindow, "model-\(purpose)", language)
                    let problems: [DownloadProblem] = [
                        .noConnection, .server(status: 503), .notOurFile, .damaged,
                        .noSpace(missing: 1_613_977_612), .notWritable,
                    ]
                    for problem in problems {
                        window.statusLabel.stringValue = ModelWindow.explain(problem)
                        window.startButton.title = Text.modelRepair()
                        #expect(clipped(in: nsWindow).isEmpty, "\(language) \(problem): \(clipped(in: nsWindow))")
                    }
                    window.statusLabel.stringValue = ModelWindow.explain(.noConnection)
                    save(nsWindow, "model-\(purpose)-failed", language)
                    window.statusLabel.stringValue = Text.modelPartial("1,61 GB / 1,61 GB")
                    #expect(clipped(in: nsWindow).isEmpty)
                }
            }
        }
    }

    @Test func moveToApplicationsAlertFollowsTheLanguage() {
        for (language, word) in [("en", "Finder"), ("tr", "Uygulamalar")] {
            inLanguage(language) {
                #expect(LaunchCheck.explanation(of: .translocated).contains(word))
                #expect(LaunchCheck.explanation(of: .diskImage).contains("DMG"))
            }
        }
    }
}
