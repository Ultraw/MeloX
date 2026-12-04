#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TASK_BUILD="$TASK_ROOT/build/local-library-preview"
TASK_APP="$TASK_BUILD/MeloX 本地音乐库.app"
mkdir -p "$TASK_APP/Contents/MacOS" "$TASK_APP/Contents/Resources" "$TASK_BUILD/module-cache"
swiftc -target "$(uname -m)-apple-macos15.0" -swift-version 5 -parse-as-library -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault -module-cache-path "$TASK_BUILD/module-cache" \
  -o "$TASK_APP/Contents/MacOS/LocalLibraryPreview" \
  "$TASK_ROOT/Tools/LocalLibrary/ModelSupport.swift" \
  "$TASK_ROOT/Tools/LocalLibrary/PreviewApp.swift" \
  "$TASK_ROOT/MeloXShared/LocalMusic/LocalMusicTrack.swift" \
  "$TASK_ROOT/MeloXShared/LocalMusic/LocalMusicFolder.swift" \
  "$TASK_ROOT/MeloXShared/LocalMusic/LocalMusicLibrary.swift" \
  "$TASK_ROOT/MeloXShared/LocalMusic/LocalMusicMetadata.swift" \
  "$TASK_ROOT/MeloXShared/LocalMusic/LocalMusicFolderScan.swift" \
  "$TASK_ROOT/MeloXShared/LocalMusic/LocalMusicFLACArtwork.swift" \
  "$TASK_ROOT/MeloXShared/LocalMusic/LocalMusicIndex.swift" \
  "$TASK_ROOT/MeloXDesktop/Features/Library/Local/DesktopLocalMusicStore.swift" \
  "$TASK_ROOT/MeloXDesktop/Features/Library/Local/DesktopLocalMusicView.swift" \
  "$TASK_ROOT/MeloXDesktop/Features/Library/Local/LocalMusicArtworkView.swift"
cat > "$TASK_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.megatron.MeloX.library-preview</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleName</key><string>MeloX 本地音乐库</string>
<key>CFBundleExecutable</key><string>LocalLibraryPreview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
TASK_ICONSET="$TASK_BUILD/AppIcon.iconset"
mkdir -p "$TASK_ICONSET"
for TASK_SIZE in 16 32 128 256 512; do
  cp "$TASK_ROOT/MeloXDesktop/Assets.xcassets/AppIcon.appiconset/AppIcon-$TASK_SIZE.png" "$TASK_ICONSET/icon_${TASK_SIZE}x${TASK_SIZE}.png"
  TASK_DOUBLE=$((TASK_SIZE * 2))
  cp "$TASK_ROOT/MeloXDesktop/Assets.xcassets/AppIcon.appiconset/AppIcon-$TASK_DOUBLE.png" "$TASK_ICONSET/icon_${TASK_SIZE}x${TASK_SIZE}@2x.png"
done
iconutil -c icns "$TASK_ICONSET" -o "$TASK_APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$TASK_APP"
printf '%s\n' "$TASK_APP"
