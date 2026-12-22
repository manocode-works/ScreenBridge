#!/bin/sh
# Build locally for both architectures. Do not use a personal team or dist/.
set -eu
cd "$(dirname "$0")"
derived="$PWD/.build/DerivedData"
app="$derived/Build/Products/Release/ScreenBridge.app"
xcodebuild -quiet -project ScreenBridge.xcodeproj -scheme ScreenBridge \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$derived" ONLY_ACTIVE_ARCH=NO 'ARCHS=arm64 x86_64' \
  DEVELOPMENT_TEAM= CODE_SIGNING_ALLOWED=NO build
cmp LICENSE "$app/Contents/Resources/LICENSE"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
for arch in arm64 x86_64; do
  lipo -archs "$app/Contents/MacOS/ScreenBridge" | grep -qw "$arch"
done
printf 'Built ScreenBridge %s (%s) at %s\n' \
  "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" \
  "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" "$app"
