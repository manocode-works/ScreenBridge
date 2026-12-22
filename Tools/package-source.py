"""Build the reproducible ScreenBridge source asset used by Homebrew."""

import gzip
import hashlib
import io
from pathlib import Path
import re
import tarfile

root = Path(__file__).resolve().parents[1]
project = "ScreenBridge.xcodeproj/project.pbxproj"
settings = (root / project).read_text()
versions = re.findall(r"MARKETING_VERSION = (\d+\.\d+\.\d+);", settings)
if len(versions) != 2 or len(set(versions)) != 1:
    raise ValueError("Debug and Release must have the same version")
if re.search(r"DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]+", settings):
    raise ValueError("Move local team settings to Local.xcconfig")

# Never archive the entire checkout. Add new build inputs deliberately.
files = ["build-app.sh", "LICENSE", "Signing.xcconfig", project]
files.extend("""
ScreenBridge/App/AppMode.swift
ScreenBridge/App/ContentView.swift
ScreenBridge/App/DisplayScalingMode.swift
ScreenBridge/App/ScreenBridgeApp.swift
ScreenBridge/Assets.xcassets/AppIcon.appiconset/Contents.json
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_128x128.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_16x16.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_16x16@2x.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_256x256.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_256x256@2x.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_32x32.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_32x32@2x.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_512x512.png
ScreenBridge/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png
ScreenBridge/Assets.xcassets/Contents.json
ScreenBridge/Capture/CaptureDisplay.swift
ScreenBridge/Capture/ScreenCaptureController.swift
ScreenBridge/Display/DisplayWindowPresenter.swift
ScreenBridge/Display/PictureProcessor.swift
ScreenBridge/Display/SampleBufferDisplayView.swift
ScreenBridge/Display/SampleBufferRenderer.swift
ScreenBridge/Info.plist
ScreenBridge/Network/DiscoveryService.swift
ScreenBridge/Network/Pairing.swift
ScreenBridge/Network/RememberedPair.swift
ScreenBridge/Network/RemoteCursor.swift
ScreenBridge/Network/RemoteInput.swift
ScreenBridge/Receiver/ReceiverPreviewView.swift
ScreenBridge/Receiver/ViewerWorkspace.swift
""".splitlines()[1:])
unlisted = {str(p.relative_to(root)) for p in (root / "ScreenBridge").rglob("*.swift")} - set(files)
if unlisted:
    raise ValueError(f"Review and add the missing Swift files: {sorted(unlisted)}")

name = f"screenbridge-{versions[0]}"
asset = root / "dist" / f"{name}.tar.gz"
asset.parent.mkdir(exist_ok=True)
output = io.BytesIO()
with gzip.GzipFile(fileobj=output, filename="", mode="wb", mtime=0) as compressed:
    with tarfile.open(fileobj=compressed, mode="w") as archive:
        for path in files:
            source = root / path
            if not source.is_file() or source.resolve() != source:
                raise ValueError(f"Expected a regular file: {path}")
            entry = tarfile.TarInfo(f"{name}/{path}")
            entry.size = source.stat().st_size
            entry.mode = 0o755 if path == "build-app.sh" else 0o644
            with source.open("rb") as stream:
                archive.addfile(entry, stream)

payload = output.getvalue()
if asset.exists():
    if asset.is_symlink() or asset.read_bytes() != payload:
        raise ValueError(f"Refusing to replace {asset.name}: move the draft or bump the release version")
else:
    with asset.open("xb") as stream:
        stream.write(payload)
print(f"{hashlib.sha256(payload).hexdigest()}  {asset.name}")
