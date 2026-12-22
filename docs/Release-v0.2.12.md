# ScreenBridge v0.2.12 Preview

ScreenBridge now uses the green Manocode icon in Finder, Launchpad and the Dock. This update leaves pairing, screen sharing and remote control unchanged.

## Upgrade with Homebrew

Quit ScreenBridge on both Macs. On each Mac with an existing Homebrew installation of ScreenBridge, run

```sh
brew update
brew upgrade manocode-works/tap/screenbridge
screenbridge
```

## First installation

Homebrew builds a universal app for Apple Silicon and Intel from source. The build requires full Xcode 26 or later. The app targets macOS 12.3 or later.

```sh
brew tap manocode-works/tap
brew install manocode-works/tap/screenbridge
screenbridge
```

The attached archive contains source code. You can also build once and copy the entire app to the second Mac. See the [installation and two-Mac setup guide](https://github.com/manocode-works/ScreenBridge/tree/v0.2.12#install).
