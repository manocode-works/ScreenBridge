# Contributing to ScreenBridge

Check existing issues before filing a bug or proposing a change. For a connection or picture problem, include the app and macOS versions on both Macs, architecture, selected resolution, frame rate, quality and scaling. Describe the smallest steps that reproduce it.

Do not post real pairing codes, Keychain contents, device names, network addresses, or screenshots of private apps. Use sample content. Report suspected security problems privately to the maintainer.

## Build and test

Use full Xcode 26 or later on macOS. From this repository:

```sh
./build-app.sh
```

The script builds a universal, locally signed release and verifies the signature, architectures and bundled license. For interactive development, open `ScreenBridge.xcodeproj`. If you use a personal signing team, put `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in an untracked `Local.xcconfig` beside `Signing.xcconfig`.

Run both [local smoke tests](README.md#local-smoke-test). For changes to capture, input, permissions or transport, test on two Macs as well. Confirm view-only access, explicit control approval, revocation on disconnect, and correct pointer mapping after resizing and entering fullscreen.

## Release asset

Run `python3 Tools/package-source.py` with Python 3.9 or later from a clean, reviewed checkout. It reads the project version and writes a deterministic source archive under `dist/`. Update its file list when adding build inputs. Extract the archive into an empty directory, rerun `./build-app.sh` there and verify the version before attaching the source to a release.

Use the SHA-256 of the exact downloaded release asset in the Homebrew formula. GitHub's automatic source downloads are different. Never replace a published asset in place.

## Pull requests

Explain the user-visible change and tests performed. Include focused regression tests where possible. Keep personal signing files, built apps and local preferences out of the patch. Identify third-party material and its license. See the [license and branding terms](LICENSE).
