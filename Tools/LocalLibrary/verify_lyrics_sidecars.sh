#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$TASK_ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TASK_BUILD="$TASK_ROOT/build/lyrics-sidecar-fix"
mkdir -p "$TASK_BUILD/module-cache"
swiftc -swift-version 5 -parse-as-library -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility \
  -module-cache-path "$TASK_BUILD/module-cache" -o "$TASK_BUILD/real-lyrics-check" \
  MeloXDesktop/Core/Models/Music/MusicModels.swift \
  MeloXDesktop/Core/Models/Music/SongAudioAvailability.swift \
  MeloXDesktop/Core/Models/Podcast/PodcastModels.swift \
  MeloXShared/MusicSources/MusicSourceTrackID.swift \
  MeloXLocalization/L10n.swift MeloXLocalization/AppLanguage.swift \
  MeloXDesktop/Core/Playback/Queue/PlaybackSource.swift \
  MeloXDesktop/Core/Settings/Playback/MusicQuality.swift \
  MeloXShared/LocalLibrary/Domain/LocalLibraryLRC.swift \
  MeloXShared/LocalLibrary/Domain/LocalLibraryTagValues.swift \
  MeloXShared/LocalLibrary/Domain/LocalLyricsSidecar.swift \
  MeloXShared/LocalMusic/LocalMusicTrack.swift MeloXShared/LocalMusic/LocalMusicFolder.swift \
  MeloXShared/LocalMusic/LocalMusicLibrary.swift MeloXShared/LocalMusic/LocalMusicMetadata.swift \
  MeloXShared/LocalMusic/LocalMusicFolderScan.swift MeloXShared/LocalMusic/LocalMusicFLACArtwork.swift \
  MeloXShared/LocalMusic/LocalMusicIndex.swift MeloXShared/LocalMusic/LocalMusicLyrics.swift \
  MeloXShared/LocalMusic/LocalLyricsDocument.swift \
  MeloXDesktop/Core/Lyrics/LyricModels.swift MeloXDesktop/Core/Lyrics/LyricSourceModels.swift \
  MeloXDesktop/Core/Lyrics/LyricParser.swift MeloXDesktop/Core/Lyrics/LyricDuetParser.swift \
  MeloXDesktop/Core/Lyrics/TTMLDocument.swift MeloXDesktop/Core/Lyrics/TTMLLyricParser.swift \
  Tests/LocalMusic/LocalLyricsSidecarChecks.swift
"$TASK_BUILD/real-lyrics-check" "$1" "$2" "$TASK_BUILD/real-lyrics-verification.json"
