import Foundation

/// The name of the app's folders for its lock, its temporary files and kept dictations. Only the app
/// itself uses the first one: a test build has its own, so that it can run beside the installed app,
/// and so has everything without the app's identifier, such as the tests.
enum AppFolder {
    static let name = name(of: Bundle.main.bundleIdentifier)

    static func name(of bundleID: String?) -> String {
        if bundleID == "local.globedictate" { return "GlobeDictate" }
        guard let bundleID, bundleID.hasPrefix("local.globedictate.") else { return "GlobeDictate-unbundled" }
        return bundleID
    }
}
