# Contributing

Thank you for helping to improve Globe Dictate.

## Reporting a problem

Open an [issue](https://github.com/basekin/GlobeDictate/issues/new/choose) with your macOS version, Mac model, app version (shown in the menu) and the steps to reproduce it. Do not include private dictated text.

## Making a change

1. For anything larger than a small fix, open an issue first so the approach can be agreed on.
2. Fork the repository and create a branch.
3. Keep the change focused and add tests for new behavior.
4. Run the tests and open a pull request.

Interface texts live in `Resources/en.lproj` and `Resources/tr.lproj`. Add each new text to both.

## Tests

```sh
swift test
```

The Python tests need the environment made by `scripts/install_sidecar.sh` and the speech model in the Hugging Face cache:

```sh
"$HOME/Library/Application Support/GlobeDictate/venv/bin/python" -m unittest discover sidecar/tests
```

## Packaging

```sh
scripts/package_release.sh
```

This writes the disk image and the update feed to `dist/release` and prints the SHA-256. It needs the maintainer's signing certificate and update key, so it works only for the maintainer. To try your own changes, use `scripts/build_app.sh`. The version comes from the file `VERSION`. Downloads are pinned by hash, and the script stops if the bundle contains your user name, home folder or e-mail address.

To check a packaged app, use its self-test instead of opening it. A second copy with the same identity breaks the Accessibility permission of the installed app:

```sh
GlobeDictate.app/Contents/MacOS/GlobeDictate --selftest <file.wav>
```

To try the windows, build with `scripts/package_release.sh --test-bundle-id local.globedictate.test`.

## License of contributions

By contributing you confirm that the work is yours, and you agree that:

- it is published under the [PolyForm Noncommercial License 1.0.0](LICENSE.md)
- Ömer Faruk Başekin may also use, change and license it under any other terms, including commercial ones
