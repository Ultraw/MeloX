#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TASK_BUILD="$TASK_ROOT/build/cloud-favorite-refresh"
mkdir -p "$TASK_BUILD"
TASK_SDK="$(xcrun --sdk macosx --show-sdk-path)"
TASK_ARCH="$(uname -m)"
xcrun swiftc -sdk "$TASK_SDK" -target "$TASK_ARCH-apple-macos15.0" \
  -swift-version 5 -parse-as-library -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -module-cache-path "$TASK_BUILD/module-cache" \
  MeloXShared/LocalLibrary/Domain/LocalLibraryModels.swift \
  MeloXShared/LocalLibrary/Domain/LocalLibraryUserContent.swift \
  MeloXShared/LocalLibrary/Domain/LocalCloudFavorites.swift \
  MeloXShared/LocalLibrary/Domain/LocalLibraryStore.swift \
  MeloXShared/LocalLibrary/Domain/SmartPlaylistRule.swift \
  MeloXShared/LocalLibrary/Domain/LocalLibraryBrowse.swift \
  MeloXDesktop/Features/Library/Local/DesktopCloudFavoriteController.swift \
  Tools/LocalLibrary/CloudRefreshChecks.swift \
  -o "$TASK_BUILD/refresh-checks"
"$TASK_BUILD/refresh-checks"
