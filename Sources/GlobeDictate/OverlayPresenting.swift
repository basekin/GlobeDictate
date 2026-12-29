import AppKit
import GlobeDictateCore

/// The on-screen feedback while starting, recording and transcribing.
protocol OverlayPresenting: AnyObject {
    /// Called when the startup animation gets to another phase.
    var onStartup: (StartupPhase) -> Void { get set }
    /// Where the startup animation can land, asked when it gets there; nil if the icon is not visible.
    var landingSite: () -> LandingSite? { get set }
    /// Once per launch, while the model loads. Any `show` or `hide` ends it.
    func playStartup()
    /// The model is ready: bring the startup animation, if it still plays, to its end.
    func finishStartup()
    /// Recording has started. Shows dust until the microphone delivers audio.
    func show()
    /// Recording is over, the text is still to come.
    func think()
    /// Nothing was heard or understood; `hide` follows unless an earlier recording is still transcribed.
    func shakeEmpty()
    /// A short sign in place of a text; `hide` follows.
    func give(_ sign: GlobeSign)
    /// Fades out, after the shake or the sign if there is one.
    func hide()
    /// A text waits to be typed with this shortcut, or from the menu if it is nil. Shown in the place of
    /// the globe as soon as that has nothing else to show.
    func tellWaiting(shortcut: String?)
    /// Nothing waits any more, or the user is just having it typed.
    func stopTelling()
    /// Voice features, about 30 times a second while recording. The first ones after `show` mean
    /// that the microphone is live.
    func update(_ features: AudioFeatures)
}

/// Used when the globe cannot be drawn. Dictation works without it.
final class NoOverlay: OverlayPresenting {
    var onStartup: (StartupPhase) -> Void = { _ in }
    var landingSite: () -> LandingSite? = { nil }
    func playStartup() {}
    func finishStartup() {}
    func show() {}
    func think() {}
    func shakeEmpty() {}
    func give(_ sign: GlobeSign) {}
    func hide() {}
    func tellWaiting(shortcut: String?) {}
    func stopTelling() {}
    func update(_ features: AudioFeatures) {}
}
