import Foundation

/// Whether the app may run from where it was opened. macOS ties permissions and the login item to
/// the place, which must therefore not vanish.
public enum LaunchLocation: Equatable, Sendable {
    case allowed
    /// macOS runs a downloaded app from a random read-only folder until Finder has moved it.
    case translocated
    /// Opened inside the downloaded DMG.
    case diskImage

    /// `isDiskImage` tells whether the volume with this mount point is an image, not a real drive.
    public init(bundlePath: String, isDiskImage: (_ mountPoint: String) -> Bool) {
        let parts = bundlePath.split(separator: "/", omittingEmptySubsequences: true)
        if parts.contains("AppTranslocation") {
            self = .translocated
        } else if parts.count > 2, parts[0] == "Volumes", isDiskImage("/Volumes/\(parts[1])") {
            self = .diskImage
        } else {
            self = .allowed
        }
    }
}
