import Foundation

/// The shared machines that test every push can be many times slower than a Mac on a desk.
private let patience: Double = ProcessInfo.processInfo.environment["CI"] == nil ? 1 : 6

/// Lets the main queue run until `condition` holds; false after `timeout`, or longer on CI.
@MainActor
func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date.now + timeout * patience
    while !condition() {
        guard Date.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}
