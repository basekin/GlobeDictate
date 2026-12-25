import Foundation

/// The name of the app's folders for its lock and its temporary files. A test build has its own, so
/// that it can run beside the installed app and does not delete a recording of that one.
enum AppFolder {
    static let name = name(of: Bundle.main.bundleIdentifier)

    static func name(of bundleID: String?) -> String {
        guard let bundleID, bundleID.hasPrefix("local.globedictate.") else { return "GlobeDictate" }
        return bundleID
    }
}
