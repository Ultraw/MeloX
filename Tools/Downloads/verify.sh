#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TASK_BUILD="$TASK_ROOT/build/download-file-settings"
mkdir -p "$TASK_BUILD/module-cache"
swiftc -swift-version 5 -parse-as-library -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility \
  -module-cache-path "$TASK_BUILD/module-cache" -o "$TASK_BUILD/storage-checks" \
  MeloXShared/Downloads/DownloadFileNaming.swift MeloXDesktop/Core/Downloads/DownloadStorage.swift \
  MeloXDesktop/Core/Storage/AppStorageLocations.swift MeloXLocalization/L10n.swift MeloXLocalization/AppLanguage.swift \
  Tests/Downloads/DownloadStorageChecks.swift
"$TASK_BUILD/storage-checks"
