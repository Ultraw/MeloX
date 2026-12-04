#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p build/audit-fixes
swiftc -swift-version 5 -parse-as-library -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility \
  -module-cache-path build/phase1/module-cache \
  MeloXShared/LocalLibrary/Domain/*.swift MeloXShared/LocalLibrary/Scanning/*.swift \
  MeloXShared/LocalLibrary/Artwork/*.swift MeloXShared/LocalMusic/LocalMusicTrack.swift \
  MeloXShared/LocalMusic/LocalMusicFolder.swift MeloXShared/LocalMusic/LocalLibraryDisplayTrack.swift \
  MeloXDesktop/Features/Library/Local/DesktopLibraryProjection.swift Tests/LocalLibrary/DesktopProjectionChecks.swift \
  -o build/audit-fixes/projection-checks
build/audit-fixes/projection-checks
MELOX_TEST_BOOKMARKS=1 Tools/LocalLibrary/verify_phase1.sh --core-only
