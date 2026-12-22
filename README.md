<img src="ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="88" alt="ScreenBridge app icon">

# ScreenBridge

ScreenBridge is a free, source-available macOS app for mirroring one Mac’s display on another over a local network. Use the same app on both Macs. View the entire desktop in a window or fullscreen, and optionally control it with your keyboard and mouse.

[Install](#install) · [Connect and control](#connect-and-control) · [Picture and performance](#picture-and-performance) · [License](#license-and-branding)

![View Another Mac with a remembered sample Mac and its Connect button](docs/Screenshots/receiver.png)

## Install

You need two Macs on the same local network. ScreenBridge builds a universal app for Apple Silicon and Intel. The deployment target is macOS 12.3, not a guarantee that every OS and hardware combination has been tested.

**Building requires full Xcode 26 or later** on a Mac that can run it. The Command Line Tools alone aren't enough. If one Mac can’t run that Xcode version, build once on the other Mac and copy the entire app bundle across.

### Install with Homebrew

The [Manocode tap](https://github.com/manocode-works/homebrew-tap) uses a versioned source archive, not a prebuilt download. Open Xcode once to complete setup, then run on each build Mac:

```sh
brew install manocode-works/tap/screenbridge
brew test manocode-works/tap/screenbridge
screenbridge
```

If prompted to add the tap, run `brew tap manocode-works/tap` and repeat the installation. After the first build, run `screenbridge` to launch it. To find the bundle for copying to the other Mac:

```sh
open -R "$(brew --prefix manocode-works/tap/screenbridge)/libexec/ScreenBridge.app"
```

For a Finder shortcut that follows upgrades, first make sure the destination is unused:

```sh
mkdir -p ~/Applications
ln -s "$(brew --prefix manocode-works/tap/screenbridge)/libexec/ScreenBridge.app" ~/Applications/ScreenBridge.app
```

### Upgrade

Quit ScreenBridge on both Macs. For existing Homebrew installations:

```sh
brew update
brew upgrade manocode-works/tap/screenbridge
brew test manocode-works/tap/screenbridge
screenbridge
```

A manually copied app is separate from Homebrew. Replace it with the updated bundle or follow the first-install steps. Recheck permissions for the copy you launch. To uninstall, revoke any remembered viewer first, then run `brew uninstall manocode-works/tap/screenbridge` and remove any shortcut you created.

### Build from source

```sh
git clone https://github.com/manocode-works/ScreenBridge.git
cd ScreenBridge
./build-app.sh
open .build/DerivedData/Build/Products/Release/ScreenBridge.app
```

The script builds both architectures and signs locally without a personal development team. This is not a notarized binary distribution.

## Connect and control

![Share This Mac with a sample display, stream quality and frame rate choices](docs/Screenshots/sender.png)

Use the **same version** on both Macs. The 0.2 series cannot connect to 0.1. Allow **Local Network** on both Macs if prompted.

1. On the sharing Mac, choose **Share This Mac**, select a display and click **Start Sharing**. If prompted, grant Screen Recording in **System Settings → Privacy & Security**, quit the app, reopen it and start sharing again.
2. On the viewer, choose **View Another Mac**. Enter the code shown on the sharing Mac, then click **Connect** beside its name. Hyphens and capitalization are optional. A mistyped code may take up to 12 seconds to time out. To skip codes on future connections, select **Remember this Mac** before connecting and confirm **Remember** on the sharing Mac.
3. Sessions start **view only**. For mouse and keyboard access, click **Allow Control** on the sharing Mac. If prompted, enable ScreenBridge in **Privacy & Security → Accessibility**, then click **Allow Control** again. Only grant this to a viewer you trust. It can interact with apps across the Mac.
4. Click inside the picture to focus it. You can click, drag, right-click, scroll and type using the sharing Mac's keyboard layout. **Esc** closes the separate fullscreen window or releases keyboard focus in the main preview. **Stop Control** keeps video running. Disconnecting revokes control.

The screenshots use sample devices. Never share your pairing code in a screenshot or issue.

## Remember this Mac

Leaving the checkbox off or choosing **Not Now** keeps the pairing temporary. Starting a new temporary sharing session generates a fresh code.

When both Macs agree, each stores a separate copy of the same random key in its local login Keychain. The typed code is not saved. ScreenBridge supports one remembered counterpart per role. The sharing Mac accepts only the remembered viewer on subsequent connections. The other Mac's name and network address can change.

Next time, choose **Start Sharing** on one Mac and click **Connect** beside its name on the other. No code is needed. If the first connection to a remembered Mac stalls for three seconds, the viewer retries once with the saved pairing. **Cancel** stops the pending connection without forgetting the Mac. Remote control still starts off and requires **Allow Control** every time.

Use **Forget Viewer…** on the sharing Mac to revoke the saved key, disconnect and show a new code. **Forget Saved Mac…** on the viewer removes only its own copy. To pair again after a lost key, forget on both sides and start over.

## Picture and performance

**On the sharing Mac**, choose resolution, quality and frame rate before starting. Stop sharing to change them. Higher resolution helps small text; a smaller resolution or **Balanced** quality can help on slower networks. The 60 fps default favors motion. At 30 fps each frame gets more of the same target bitrate.

**On the viewer**, click the expand button for fullscreen. Change scaling in the toolbar or **View** menu:

- **Fit** shows the entire desktop without distortion. Expect black bars if the displays have different proportions.
- **Fill** covers the viewer and crops some edges.
- **Stretch** fills the window by changing the proportions.

ScreenBridge mirrors a display. It doesn't extend the desktop or add source detail by upscaling to a larger screen. The sharing Mac's scaling control affects its local preview only.

**Natural** preserves the stream's colors with light sharpening. **Original** bypasses extra GPU processing. **Enhanced** and **Vivid** increase contrast and saturation. Under **Custom**, use the sliders or type saturation, contrast and gamma, then press Return. Changes stay on the viewer. If processing falls behind, the viewer temporarily skips sharpening and high-quality scaling until movement stops.

### Troubleshooting

- **No nearby Macs:** Confirm both are on the same local network, sharing is running, and Local Network access is allowed. Refresh **Nearby Macs**.
- **Stream ended or protocol mismatch:** Quit old copies with ⌘Q. Check the version beside ScreenBridge on both Macs before reconnecting.
- **Choppy motion:** Open **Control enabled** or **View only** during motion to compare decoded and rendered frames per second. Zero is normal for a still desktop. If both numbers are low, try a lower resolution. If only rendering falls behind, try **Original**.
- **Clicks do nothing:** Check **Allow Control** after each connection. Compare **Clicks sent** on the viewer with **Clicks received** on the sharing Mac. These counters record presses, not whether the app acted on them.

## Local smoke test

Run from the project directory on macOS. This uses generated video and a local network connection. It collects simulated input events in memory without posting them to the desktop.

```sh
check_dir=$(mktemp -d)
xcrun swiftc ScreenBridge/App/DisplayScalingMode.swift ScreenBridge/Network/*.swift \
  ScreenBridge/Display/PictureProcessor.swift \
  ScreenBridge/Display/SampleBufferRenderer.swift ScreenBridge/Receiver/ReceiverPreviewView.swift \
  ScreenBridge/Receiver/ViewerWorkspace.swift ScreenBridge/Capture/CaptureDisplay.swift \
  ScreenBridge/Display/DisplayWindowPresenter.swift \
  ScreenBridge/Display/SampleBufferDisplayView.swift Tests/InputChecks.swift -o "$check_dir/checks"
"$check_dir/checks"
xcrun swiftc ScreenBridge/App/DisplayScalingMode.swift ScreenBridge/Network/*.swift \
  ScreenBridge/Display/PictureProcessor.swift \
  ScreenBridge/Display/SampleBufferRenderer.swift ScreenBridge/Receiver/ReceiverPreviewView.swift \
  ScreenBridge/Capture/CaptureDisplay.swift Tests/ReceiverViewChecks.swift -o "$check_dir/view-checks"
"$check_dir/view-checks"
```

## License and branding

ScreenBridge is source-available under the [MIT License with Commons Clause v1.0 and branding terms](LICENSE). Keep the complete license with distributed copies. The ScreenBridge name and logo are reserved by Dejan Mančić. See the license for the sale restriction and the terms for modified distributions.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for build, testing and pull request guidance.
