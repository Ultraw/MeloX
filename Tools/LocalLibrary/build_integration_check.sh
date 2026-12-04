#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TASK_BUILD="$TASK_ROOT/build/phase2"
mkdir -p "$TASK_BUILD"
if [[ "${1:-}" == "--no-build" ]]; then
  shift
else
  xcodebuild -project MeloX.xcodeproj -scheme 'MeloX Desktop' -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath build/phase1/DerivedData-macOS \
    -jobs 4 CODE_SIGNING_ALLOWED=NO build > "$TASK_BUILD/xcode-integration-build.log" 2>&1
fi
TASK_EMPTY_QUEUE=false
if [[ "${1:-}" == "--empty-queue" ]]; then
  TASK_EMPTY_QUEUE=true
  shift
fi
TASK_UI_ONLY=false
if [[ "${1:-}" == "--ui-only" ]]; then
  TASK_UI_ONLY=true
  shift
fi
TASK_MUSIC="${1:-$HOME/Music}"
TASK_APP="$TASK_BUILD/MeloX 仓库验证.app"
ditto "$TASK_ROOT/build/phase1/DerivedData-macOS/Build/Products/Debug/MeloX Desktop.app" "$TASK_APP"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.megatron.MeloX.phase2check' "$TASK_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName MeloX 仓库验证' "$TASK_APP/Contents/Info.plist"
cp MeloXDesktop/MeloXDesktop.entitlements "$TASK_BUILD/Check.entitlements"
# The disposable verification bundle keeps its sandbox and gets only read access to Music.
# Production target entitlements remain unchanged; metadata and cache output stay in this bundle's container.
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.assets.music.read-only bool true' "$TASK_BUILD/Check.entitlements"
codesign --force --sign - --entitlements "$TASK_BUILD/Check.entitlements" "$TASK_APP"
if [[ "$TASK_EMPTY_QUEUE" == true ]]; then
  TASK_QUEUE_ENV=()
  if [[ -n "${MELOX_LOCAL_LIBRARY_ROOT:-}" ]]; then
    TASK_QUEUE_ENV=(--env "MELOX_LOCAL_LIBRARY_ROOT=$MELOX_LOCAL_LIBRARY_ROOT")
  fi
  open -n "${TASK_QUEUE_ENV[@]}" "$TASK_APP" --args --verify-empty-local-queue -player.playbackSnapshot ''
elif [[ "$TASK_UI_ONLY" == true ]]; then
  open -n "$TASK_APP"
else
  open -n "$TASK_APP" --args --verify-local-library "$TASK_MUSIC"
fi
printf '%s\n' "$TASK_APP"
if [[ "$TASK_EMPTY_QUEUE" == true ]]; then
  TASK_QUEUE_ROOT="${MELOX_LOCAL_LIBRARY_ROOT:-$HOME/Library/Containers/local.megatron.MeloX.phase2check/Data/Library/Application Support/LocalMusic}"
  printf '%s\n' "$TASK_QUEUE_ROOT/empty-queue-verification.json"
elif [[ "$TASK_UI_ONLY" != true ]]; then
  printf '%s\n' "$HOME/Library/Containers/local.megatron.MeloX.phase2check/Data/Library/Application Support/LocalMusic/engine-verification.json"
fi
