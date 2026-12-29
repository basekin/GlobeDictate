# Changelog

## v0.0.7 (2026-12-29)

- **A settings window.** All choices are now in one place, under **Settings…** in the menu, in three tabs: General, Dictation and Model. Point at an ⓘ to read what a setting does.
- **Light or dark.** Under **Appearance**, let the app follow your Mac or keep it light or dark.
- **Your clipboard stays yours.** A dictation that could not be finished now waits inside the app instead of replacing what you copied. Put the cursor where you want it and press fn+V.
- **Corrections while you speak.** Mistakes are fixed during your pauses, so much less of a long dictation is deleted and typed again at the end.
- **Memory back when you are away.** After 30 minutes without a dictation, the speech model leaves memory and frees about 1.7 GB. It loads again when you dictate. You choose how long it waits.
- **Your choice.** If you prefer how v0.0.6 handled the clipboard and corrections, switch back under **Dictation**.

## v0.0.6 (2026-12-26)

- **Your text stays where you are typing.** Long dictations are now completed in place. They end up on the clipboard far less often, mainly when you type, click or switch apps before they are finished.
- **Live typing keeps going.** It no longer stops in the middle of a long sentence because an earlier word changed.
- **No more words from noise.** Air conditioning, fans, car horns or silence no longer make the app type words nobody said. People talking near you can still be picked up.
- **Faster endings.** The final text is prepared while you speak. A dictation of three and a half minutes that took 17 seconds to finish now takes about one.
- **Better with two languages.** The language is checked again after every pause, so a hum no longer switches a whole dictation to English, and you can change between Turkish and English along the way.
- **Less memory.** The app now uses about 2 GB while waiting instead of up to 4.6 GB after long dictations.
- **Safer corrections in terminals.** Before correcting the end of a dictation, the app looks at the screen, if the terminal allows it, to make sure it deletes only its own letters.

## v0.0.5 (2026-12-25)

- **Updates from inside the app.** When there is a new version, a small dot appears on the menu bar icon and the menu offers the update. Nothing is downloaded or installed until you click.
- **Your dictation comes first.** An update restarts the app only after your dictation has been typed.
- **Permissions are meant to stay.** From this version on, every release carries the same signature, so macOS can recognize an update as the same app.
- **You decide.** Look for updates whenever you like, or switch the daily check off in the menu.

## v0.0.4 (2026-12-25)

- **New shortcut.** The default is now fn+M instead of ⌃⌥M, and you can choose your own in the menu under **Shortcut…**.
- **Hands-free mode.** Hold fn and press M twice, then speak for up to 5 minutes without holding anything. Press fn+M once more to finish.
- **The globe has a fixed place.** It appears at the bottom of the screen instead of next to the pointer, and is a little smaller.
- **Startup animation.** It is smaller too, and flies to the menu bar from the bottom of the screen.
- **Safer endings.** Locking the screen, switching users or putting the Mac to sleep ends a dictation. Its text waits on the clipboard instead of being pasted.

## v0.0.3 (2026-12-25)

The first public release.

- **Types along with you.** A word starts to appear while you are still saying it and is corrected once it is complete.
- **Turkish and English interface.** The app follows the language of your Mac.
- **Easier on the battery.** In noisy places, recognition pauses when you stop speaking.
- **Safer corrections.** The app checks where it is typing before every letter, and stops at once if you type, click or switch windows.

## v0.0.2-beta (2026-12-24, private preview)

- Live typing while you speak.
- A self-contained app: no Terminal, Python or source code needed.
- The app downloads the speech model itself, and an interrupted download can be resumed.

## v0.0.1 (2026-12-24, private preview)

- Push-to-talk dictation in Turkish and English, entirely on the Mac.
- The dotted globe that reacts to your voice, the startup animation and the spinning menu bar icon.
- The clipboard is preserved, and dictations in quick succession are queued.
