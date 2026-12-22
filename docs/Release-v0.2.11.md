# ScreenBridge v0.2.11 Preview

Mirror a Mac display on a second Mac over your local network. Both Macs run the same app. See the whole desktop in **Fit**, or choose **Fill** or **Stretch**. Control is optional and starts off for every connection.

## Highlights

- Discover nearby Macs and pair with a code. Both sides can agree to remember the pairing in their local Keychains.
- Click **Connect** once beside a remembered Mac. ScreenBridge retries a stalled connection once and sends the first frame even when the desktop is still.
- Choose a resolution and a 30 or 60 fps target on the sharing Mac. Adjust the picture independently on the viewer.
- Use **Natural** for light sharpening without boosting contrast. **Custom** offers sliders and numeric entry.
- With control enabled, see cursor changes over text, links and window edges.

## Install

Requires two Macs on the same local network. Homebrew compiles the universal Intel and Apple Silicon app from source. **Full Xcode 26 or later** is required to build. The app targets macOS 12.3; the build Mac must support the required Xcode version.

```sh
brew install manocode-works/tap/screenbridge
brew test manocode-works/tap/screenbridge
screenbridge
```

Alternatively, build on one Mac and copy the entire app to the other. See the [source build and two-Mac instructions](https://github.com/manocode-works/ScreenBridge#install). The release asset is source code, not a notarized app.

## Connect

Allow Local Network on both Macs. On the sharing Mac, allow Screen Recording, choose **Share This Mac** and start sharing. On the viewer, choose **View Another Mac**, enter the pairing code and click **Connect**. Only grant Accessibility and click **Allow Control** on the sharing Mac if you trust the viewer to interact with your apps.

## Upgrade and compatibility

Quit the app on both Macs. For an existing Homebrew installation, run:

```sh
brew update
brew upgrade manocode-works/tap/screenbridge
brew test manocode-works/tap/screenbridge
screenbridge
```

For earlier manual builds, replace both copies or use the first-install steps. Check permissions after upgrading. Use the same version on both Macs: 0.2 cannot connect to 0.1. This preview mirrors an existing display; it does not extend the desktop. Actual frame rate depends on the Macs, resolution and network.

The source archive and app include the [MIT License with Commons Clause v1.0 and branding terms](https://github.com/manocode-works/ScreenBridge/blob/main/LICENSE).
