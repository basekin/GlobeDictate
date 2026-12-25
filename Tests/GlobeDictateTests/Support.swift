import Foundation

/// Lets the main queue run until `condition` holds; false after `timeout`.
@MainActor
func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date.now + timeout
    while !condition() {
        guard Date.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}
