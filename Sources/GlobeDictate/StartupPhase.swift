/// How the big globe on the screen and the icon in the menu bar take turns at startup.
enum StartupPhase {
    /// The big one is being formed; the icon must not show a globe yet.
    case playing
    /// It is on its way to the icon.
    case flying
    /// It has reached the icon, or fades out where it is: now the icon is the globe.
    case arrived
    /// It was interrupted, by a hotkey press or an error. The icon goes on by itself.
    case cancelled
}
