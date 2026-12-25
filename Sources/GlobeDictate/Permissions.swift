import AppKit
import AVFoundation

/// The two permissions the app needs. Reading them never shows a dialog.
enum Permission: CaseIterable {
    case microphone, accessibility

    var isGranted: Bool {
        switch self {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: AXIsProcessTrusted()
        }
    }

    static var allGranted: Bool { allCases.allSatisfy(\.isGranted) }

    /// Shows the system's dialog if it can still be shown, otherwise the settings pane.
    /// `onGranted` runs on the main thread if the user allows it in the microphone dialog.
    func request(onGranted: @escaping @MainActor () -> Void = {}) {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { isGranted in
                    if isGranted { DispatchQueue.main.async(execute: onGranted) }
                }
            } else {
                openSettings("Privacy_Microphone")
            }
        case .accessibility:
            // Asking is what adds the app to the list in System Settings.
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            openSettings("Privacy_Accessibility")
        }
    }

    private func openSettings(_ pane: String) {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
        )
    }
}
