import AppKit
import DiskArbitration
import GlobeDictateCore

/// Stops an app that was opened in the DMG or before it was moved, with an explanation.
@MainActor
enum LaunchCheck {
    static func quitIfNotInstalled() {
        let location = LaunchLocation(bundlePath: Bundle.main.bundlePath, isDiskImage: isDiskImage)
        guard location != .allowed else { return }
        Log.app.notice("not installed: \(String(describing: location), privacy: .public)")
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = Text.launchTitle()
        alert.informativeText = explanation(of: location)
        alert.addButton(withTitle: Text.menuQuit())
        alert.window.level = .floating
        alert.runModal()
        exit(0)
    }

    static func explanation(of location: LaunchLocation) -> String {
        let reason = location == .diskImage
            ? Text.launchDiskImage()
            : Text.launchTemporary()
        return reason + "\n\n" + Text.launchThen()
    }

    private static func isDiskImage(_ mountPoint: String) -> Bool {
        guard let session = DASessionCreate(nil),
              let disk = DADiskCreateFromVolumePath(nil, session, URL(fileURLWithPath: mountPoint) as CFURL),
              let description = DADiskCopyDescription(disk) as? [CFString: Any]
        else { return false }
        return description[kDADiskDescriptionDeviceModelKey] as? String == "Disk Image"
    }
}
