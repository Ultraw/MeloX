#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TASK_BUILD="$TASK_ROOT/build/phase2"
TASK_APP="$TASK_BUILD/BeatAnalysisCheck.app"
mkdir -p "$TASK_APP/Contents/MacOS" "$TASK_APP/Contents/Resources" "$TASK_BUILD/beat-module-cache"
swiftc -swift-version 5 -parse-as-library -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility \
  -module-cache-path "$TASK_BUILD/beat-module-cache" -o "$TASK_APP/Contents/MacOS/BeatAnalysisCheck" \
  MeloXDesktop/Core/Playback/AutoMix/AutoMixAudioAnalyzer.swift \
  MeloXDesktop/Core/Playback/AutoMix/BeatNetFeatureExtractor.swift \
  MeloXDesktop/Core/Playback/Queue/PlaybackSource.swift \
  MeloXDesktop/Core/Models/Music/SongAudioAvailability.swift \
  MeloXDesktop/Core/Settings/Playback/MusicQuality.swift \
  MeloXDesktop/Core/Storage/AppStorageLocations.swift \
  MeloXShared/LocalMusic/LocalMusicFolder.swift \
  MeloXLocalization/L10n.swift MeloXLocalization/AppLanguage.swift Tools/LocalLibrary/BeatAnalysisCheck.swift
ditto 'build/phase1/DerivedData-macOS/Build/Products/Debug/MeloX Desktop.app/Contents/Resources/BeatNetBDA.mlmodelc' \
  "$TASK_APP/Contents/Resources/BeatNetBDA.mlmodelc"
cat > "$TASK_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.megatron.MeloX.beat-check</string>
<key>CFBundleExecutable</key><string>BeatAnalysisCheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
"$TASK_APP/Contents/MacOS/BeatAnalysisCheck" "$1" "$TASK_BUILD/beat-analysis.json"
