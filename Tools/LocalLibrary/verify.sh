#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
TASK_BUILD="$TASK_ROOT/build/local-library-tests"
mkdir -p "$TASK_BUILD/module-cache"
python3 Tools/LocalLibrary/create_fixtures.py "$TASK_BUILD/fixtures"
TASK_CORE=(
  MeloXShared/LocalLibrary/Domain/LocalLibraryLRC.swift
  MeloXShared/LocalLibrary/Domain/LocalLibraryTagValues.swift
  MeloXShared/LocalMusic/LocalMusicTrack.swift
  MeloXShared/LocalMusic/LocalMusicFolder.swift
  MeloXShared/LocalMusic/LocalMusicLibrary.swift
  MeloXShared/LocalMusic/LocalMusicMetadata.swift
  MeloXShared/LocalMusic/LocalMusicFolderScan.swift
  MeloXShared/LocalMusic/LocalMusicFLACArtwork.swift
  MeloXShared/LocalMusic/LocalMusicIndex.swift
)
TASK_MODELS=(
  MeloXDesktop/Core/Models/Music/MusicModels.swift
  MeloXDesktop/Core/Models/Music/SongAudioAvailability.swift
  MeloXDesktop/Core/Models/Podcast/PodcastModels.swift
  MeloXShared/MusicSources/MusicSourceTrackID.swift
  MeloXLocalization/L10n.swift MeloXLocalization/AppLanguage.swift
  MeloXDesktop/Core/Playback/Queue/PlaybackSource.swift
  MeloXDesktop/Core/Settings/Playback/MusicQuality.swift
)
TASK_FLAGS=(-swift-version 5 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility -module-cache-path "$TASK_BUILD/module-cache")
swiftc "${TASK_FLAGS[@]}" -parse-as-library -o "$TASK_BUILD/checks" \
  "${TASK_MODELS[@]}" "${TASK_CORE[@]}" Tests/LocalMusic/LocalMusicLibraryChecks.swift
"$TASK_BUILD/checks" "$TASK_BUILD/fixtures"
swiftc "${TASK_FLAGS[@]}" -typecheck "${TASK_MODELS[@]}" "${TASK_CORE[@]}" \
  MeloXDesktop/Features/Library/Local/DesktopLocalMusicStore.swift \
  MeloXDesktop/Features/Library/Local/DesktopLocalMusicView.swift \
  MeloXDesktop/Features/Library/Local/LocalMusicArtworkView.swift MeloXDesktop/Shared/DesktopArtworkView.swift \
  MeloXDesktop/Shared/DesktopCollapsibleSearch.swift
printf '%s\n' 'Production models, local library, and SwiftUI wall typechecks passed.'
