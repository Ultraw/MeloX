#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
# Honor a caller-selected Xcode; use an installed default without changing system xcode-select.
if [[ -z "${DEVELOPER_DIR:-}" ]] && ! xcodebuild -version >/dev/null 2>&1 && [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
TASK_BUILD="$TASK_ROOT/build/phase1"
mkdir -p "$TASK_BUILD/module-cache"
# These checks exercise real store/scanner code with a controlled metadata reader and persistence driver.
# They are independent of TagLib and SwiftData, and are not a substitute for the full checks below.
swiftc -swift-version 5 -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility \
  -module-cache-path "$TASK_BUILD/module-cache" -o "$TASK_BUILD/core-checks" \
  MeloXShared/LocalLibrary/Domain/*.swift MeloXShared/LocalLibrary/Scanning/*.swift \
  MeloXShared/LocalLibrary/Artwork/*.swift Tests/LocalLibrary/CoreChecks.swift
python3 Tools/LocalLibrary/create_fixtures.py "$TASK_BUILD/fixtures"
"$TASK_BUILD/core-checks" "$TASK_BUILD/fixtures/cover.jpg" | tee "$TASK_BUILD/core-checks.log"
if [[ "${1:-}" == "--core-only" ]]; then
  printf '%s\n' 'Core-only check finished. TagLib, SwiftData, app integration and Xcode builds remain unverified.'
  exit 0
fi
export MELOX_LOCAL_LIBRARY_FIXTURES="$TASK_BUILD/fixtures"
swift test -j 4 --scratch-path "$TASK_BUILD/SwiftPM" 2>&1 | tee "$TASK_BUILD/swiftpm-tests.log"
xcodebuild -project MeloX.xcodeproj -scheme 'MeloX Desktop' -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$TASK_BUILD/DerivedData-macOS" \
  CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$TASK_BUILD/xcode-macos.log"
xcodebuild -project MeloX.xcodeproj -scheme MeloX -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$TASK_BUILD/DerivedData-iOS" \
  CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$TASK_BUILD/xcode-ios.log"
