#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TASK_BUILD="$TASK_ROOT/build/phase2"
mkdir -p "$TASK_BUILD"
Tools/LocalLibrary/verify_phase1.sh --core-only
swiftc -swift-version 5 -parse-as-library -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -module-cache-path build/phase1/module-cache \
  MeloXDesktop/Core/Playback/Engine/AudioPlaybackFormat.swift Tests/LocalLibrary/AudioPlaybackFormatChecks.swift \
  -o "$TASK_BUILD/audio-format-checks"
"$TASK_BUILD/audio-format-checks" build/phase1/fixtures/embedded.flac
export MELOX_LOCAL_LIBRARY_FIXTURES="$TASK_ROOT/build/phase1/fixtures"
swift test -j 4 --scratch-path build/phase1/SwiftPM 2>&1 | tee "$TASK_BUILD/core-tests.log"
xcodebuild -project MeloX.xcodeproj -scheme 'MeloX Desktop' -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/phase1/DerivedData-macOS \
  -jobs 4 CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$TASK_BUILD/xcode-macos.log"
xcodebuild -project MeloX.xcodeproj -scheme MeloX -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/phase1/DerivedData-iOS \
  -jobs 4 CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$TASK_BUILD/xcode-ios.log"
