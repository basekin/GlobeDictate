import Foundation

/// Owns `object` and, when dropped on any thread, keeps it alive a little longer and releases it
/// on the main thread.
///
/// An AVAudioEngine must not go away while it posts a configuration change: that happens on an
/// internal queue which the engine's teardown waits for. The delay lets the notification finish.
final class DelayedRelease<Object: AnyObject> {
    let object: Object
    private let delay: TimeInterval

    init(_ object: Object, delay: TimeInterval = 1) {
        self.object = object
        self.delay = delay
    }

    deinit {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [object] in
            withExtendedLifetime(object) {}
        }
    }
}
