<div align="center">

<img src="assets/logo.png" width="128" alt="Globe Dictate logo">

# Globe Dictate

**Hold a key, speak, and your words are typed at the cursor.**<br>
Private, on-device dictation for the Mac, with a globe that moves with your voice.

[**Download for Mac**](https://github.com/basekin/GlobeDictate/releases/latest) · [Website](https://basekin.github.io/GlobeDictate/) · [Release notes](CHANGELOG.md) · [Report a bug](https://github.com/basekin/GlobeDictate/issues/new/choose)

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/basekin)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/listening-dark.gif">
  <img src="assets/listening-light.gif" width="300" alt="The dotted globe forms and swells in red where the voice is loud">
</picture>

</div>

| Category | Badges |
|---|---|
| License | [![License: PolyForm Noncommercial 1.0.0](https://img.shields.io/badge/license-PolyForm%20Noncommercial%201.0.0-blue)](LICENSE.md) |
| Release | [![Latest release](https://img.shields.io/github/v/release/basekin/GlobeDictate)](https://github.com/basekin/GlobeDictate/releases/latest) [![Downloads](https://img.shields.io/github/downloads/basekin/GlobeDictate/total)](https://github.com/basekin/GlobeDictate/releases) |
| Platform | ![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-black?logo=apple) ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-M1%2B-black) |
| Built with | ![Swift 6.1](https://img.shields.io/badge/Swift-6.1-F05138?logo=swift&logoColor=white) ![Python 3.13](https://img.shields.io/badge/Python-3.13-3776AB?logo=python&logoColor=white) |
| Build | [![Tests](https://github.com/basekin/GlobeDictate/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/basekin/GlobeDictate/actions/workflows/tests.yml) |

## Features

- **Push to talk.** Hold <kbd>fn</kbd><kbd>M</kbd>, speak, release.
- **Hands-free.** Hold <kbd>fn</kbd> and press <kbd>M</kbd> twice, then speak with your hands free for up to 5 minutes.
- **Your own shortcut.** Change it in the settings.
- **Updates in one click.** The menu tells you when there is a new version.
- **Types while you speak.** Words appear letter by letter, and mistakes are corrected in your pauses.
- **Ignores background noise.** Fans, air conditioning or car horns do not turn into words.
- **Private.** Speech recognition runs on your Mac. Audio and text are never sent anywhere.
- **Turkish and English.** The spoken language is detected automatically.
- **Careful with your work.** If you type, click or switch apps, live typing stops at once. The text waits in the app until you press <kbd>fn</kbd><kbd>V</kbd> where you want it, and your clipboard is left alone.
- **Gives memory back.** The speech model leaves memory when you have not dictated for a while.
- **Light or dark.** Follows your Mac, or stays the way you choose.
- **Out of the way.** It lives in the menu bar and has no Dock icon.

## Install

**Requirements:** a Mac with Apple silicon (M1 or later), macOS 14 or later, about 2.5 GB of free disk space. Globe Dictate uses about 2 GB of memory while waiting and up to 3.5 GB while you speak. After 30 minutes without a dictation it frees about 1.7 GB. Intel Macs are not supported.

1. Download `GlobeDictate-<version>-mac-arm64.dmg` from the [latest release](https://github.com/basekin/GlobeDictate/releases/latest), open it and drag **GlobeDictate** to **Applications**.
2. Open it from Applications. The app is not notarized by Apple yet, so macOS blocks the first launch. Allow it once:
   - **macOS 15 or later:** click **Done** in the warning. Go to **System Settings > Privacy & Security**, scroll to **Security**, click **Open Anyway** and confirm.
   - **macOS 14:** Control-click the app, choose **Open**, then **Open** again.
3. Click **Download model** (1.61 GB, once, from Hugging Face).
4. Grant the **Microphone** and **Accessibility** permissions.

**Updating:** a dot on the menu bar icon means there is a new version. Choose **Update available** in the menu and click **Install Update**. **Check for updates…** looks at once.

**Coming from v0.0.4 or earlier:** those versions cannot update themselves. Quit the app, drag the new version over the old one and repeat steps 2 and 4 once more. If the old Accessibility entry looks enabled but does not work, remove it with **−** and add the app again.

## Use

| | |
|---|---|
| **Push to talk** | Hold <kbd>fn</kbd><kbd>M</kbd>, speak, release |
| **Hands-free** | Hold <kbd>fn</kbd>, press <kbd>M</kbd> twice and speak. Press <kbd>fn</kbd><kbd>M</kbd> once more to finish |
| **Type the waiting text** | Put the cursor where you want it and press <kbd>fn</kbd><kbd>V</kbd> |
| **Change the shortcut** | **Settings… > General > Shortcut** in the menu |

The globe appears at the bottom of the screen while it listens. Wait for it to disappear before you press Return: the last words may still be corrected. Do not press Return during a correction either, or a half-finished text is sent.

### When a text could not be finished

If you type, click or switch apps while a text is being typed, or if a hands-free dictation ends on its own, for example because you lock the screen, the text waits inside the app. The globe shows **fn + V** for a few seconds. Put the cursor where you want the text and press <kbd>fn</kbd><kbd>V</kbd>, or choose **Type the waiting text** in the menu.

The text waits for up to an hour, in memory only. It survives a restart of the app, but not of the Mac.

### Where it types

| Where | How the text arrives |
|---|---|
| Terminal, iTerm2, Ghostty, Warp, kitty and other known terminals | Typed while you speak |
| Mac apps that expose their text fields, such as TextEdit, Notes and Safari | Typed while you speak |
| Chrome, VS Code, Slack and other Chromium or Electron apps | Pasted when you release the keys |

## Settings

Choose **Settings…** in the menu. Every choice is kept at once. Point at an **ⓘ** to read what a setting does.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/settings-dark.png">
  <img src="assets/settings-light.png" alt="The three tabs of the settings window: General, Dictation and Model">
</picture>

| Tab | Setting | Choices |
|---|---|---|
| **General** | Launch at login | On or off |
| | Check for updates automatically | On (default) or off |
| | Appearance | **System** (default), Light or Dark |
| | Shortcut | <kbd>fn</kbd><kbd>M</kbd> (default) or your own |
| | Permissions | Shows what is missing and helps you grant it |
| **Dictation** | Type while speaking | On (default), or paste everything at the end |
| | Corrections | **While speaking, in the pauses** (default), or when the dictation ends |
| | Unfinished text | **Keep it in the app** (default), or put it on the clipboard |
| **Model** | Model | The speech model, if more than one is on your Mac |
| | Free the memory | After 15 minutes, **30 minutes** (default), 1 hour or 3 hours, or never |

## Known limits

- One recording lasts up to 120 seconds with the keys held, and up to 5 minutes hands-free.
- Shortcuts with <kbd>fn</kbd> do not work in password fields, and most keyboards not made by Apple do not send <kbd>fn</kbd> to the Mac. Choose another shortcut there.
- If releasing <kbd>fn</kbd> opens the emoji picker or switches the input source, set **System Settings > Keyboard > Press 🌐 key to** to **Do Nothing**.
- Do not dictate into single-key screens such as y/n prompts or Vim's normal mode. Letters act as commands there.
- The language is detected between pauses. Single English words in a Turkish sentence are fine. If you switch languages, pause briefly first; the first words may appear in the old language and are corrected about 2 seconds later.
- Other languages are not supported yet. Speech in them comes out as Turkish or English text.
- Background noise is ignored, but other people talking near you may be typed as well.
- To correct something further back, the app deletes its own text up to there and types it again. This can take a few seconds. If you speak for minutes without a pause, more is left for the end.
- The first dictation after the memory was freed starts typing a little later.

## Privacy

The app goes online for two things only:

- **The speech model**, when you click **Download model**.
- **Updates.** Once a day it asks GitHub whether there is a new version. The request holds no identifier, no cookie and nothing about you or your dictations. As with any web request, GitHub sees your IP address. Switch it off with **Check for updates automatically** in the settings.

Speech recognition runs offline. Transcripts are never written to the log, and recordings are deleted as soon as they are transcribed.

**For debugging only**, you can keep your own dictations on your Mac. This is off by default, and nothing is kept unless you switch it on yourself:

```sh
defaults write local.globedictate KeepRecordings -bool true   # on
defaults delete local.globedictate KeepRecordings             # off
```

While it is on, the audio and text of each dictation are stored in `~/Library/Application Support/GlobeDictate/recordings`. They never leave your Mac and are deleted after 7 days, or earlier above 500 MB. Delete the folder to remove them at once.

To notice a shortcut with <kbd>fn</kbd>, the app sees key presses while it runs. It reacts only to its own shortcuts and never stores or logs keys.

## Roadmap

Nothing is announced for the next version yet. See the [changelog](CHANGELOG.md) for what has shipped, and share your ideas in the [issues](https://github.com/basekin/GlobeDictate/issues).

## Build from source

You need the Command Line Tools (`xcode-select --install`; Xcode is not required) and Python 3.13 from [python.org](https://www.python.org/downloads/).

```sh
git clone https://github.com/basekin/GlobeDictate.git
cd GlobeDictate
scripts/install_sidecar.sh   # Python environment for speech recognition
scripts/build_app.sh         # builds, signs and installs ~/Applications/GlobeDictate.app
```

Without an Apple Development certificate the build is signed ad hoc, and macOS asks for the permissions again after every build. [CONTRIBUTING.md](CONTRIBUTING.md) covers tests and packaging.

### How it works

| Part | Role |
|---|---|
| `Sources/GlobeDictate` | The Mac app: shortcut, recording, typing, menu, and the globe drawn with Metal |
| `Sources/GlobeDictateCore` | Logic without system dependencies |
| `sidecar` | A local Python process that runs Whisper large-v3-turbo with [MLX](https://github.com/ml-explore/mlx) |

## Support the project

Globe Dictate is free, with no ads, no account and no tracking. It is built by one person in spare time.

If it saves you some typing, **[buy me a coffee for $5](https://ko-fi.com/basekin)** ☕. Your support goes toward an Apple Developer membership ($99 a year), which would remove the security warning at first launch.

Not able to donate? A ⭐ on this repository or telling a friend helps too.

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and please follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security problems privately, as described in [SECURITY.md](SECURITY.md).

## License

Globe Dictate is source-available and free for noncommercial use under the [PolyForm Noncommercial License 1.0.0](LICENSE.md).

| | |
|---|---|
| ✅ Allowed | Personal and other noncommercial use, reading and changing the code, forking, sharing noncommercial versions |
| ❌ Not allowed | Commercial use of the app or the code, including selling it or building it into a paid product |
| ❌ Not allowed | Publishing your version under the Globe Dictate name, logo or artwork, see [TRADEMARKS.md](TRADEMARKS.md) |

This table is a summary; the license text applies. Bundled third-party software keeps its own licenses, see [NOTICE](NOTICE).
