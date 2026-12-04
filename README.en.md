# MeloX Desktop

[简体中文](README.md) · [English](README.en.md)

A native macOS music player and local lossless library manager, based on the desktop edition of [youshen2/MeloX](https://github.com/youshen2/MeloX). This fork adds library browsing inspired by classic iTunes, with a focus on FLAC collections.

This fork maintains macOS only. NetEase Cloud Music, animated lyrics, the ten-band equalizer and AutoMix continue to use the existing playback system.

## Added in this fork

- **Persistent local library:** multiple authorized folders, incremental scanning, a separate SwiftData index, detailed audio tags and deduplicated artwork.
- **Artist, album and song views:** artwork walls by default, list mode, four artwork sizes and independent sorting.
- **Column browser:** linked decade, album-artist and album filters, live search, sortable tables and configurable columns.
- **Alphabet navigation:** ordered `#`, `A–Z` sections, Chinese pinyin initials and a floating index near the scrollbar.
- **Smart playlists:** dynamic rules for formats, years, ratings, play counts and dates.
- **Context menus:** favorites, ratings, existing or new playlists, and selection-aware actions for tracks, albums and artists.
- **Safe removal:** separate library-only removal and Move to Trash operations, with previews and removal records.
- **Local lyrics:** sidecars before embedded lyrics, including album-suffixed filenames, Unicode variations and duplicate timestamp handling.
- **Download naming:** flat `Artist - Title` filenames by default, optional album folders, configurable placeholders and a live preview.
- **Desktop controls:** collapsible search, resizable lyrics and queue sidebars, and context-menu shortcuts to the relevant settings.

Browsing and filtering the library does not automatically replace the playback queue. Local favorites, ratings and playlists are stored independently.

## Screenshots

![Local album wall](docs/screenshots/local-library/albums-wall.png)

![Track list and decade browser](docs/screenshots/local-library/songs-column-browser.png)

[Library guide](docs/LOCAL_LIBRARY.md) · [Download naming](docs/DOWNLOAD_FILES.md)

## Build

Deployment target: macOS 15.0+. Current development builds are verified with Xcode 27.2. The project contains one app target and scheme: `MeloX Desktop`.

```sh
open MeloX.xcodeproj
```

Select `MeloX Desktop` and `My Mac`, configure your signing team and run. For a command-line build:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project MeloX.xcodeproj -scheme 'MeloX Desktop' \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
```

`bash build_macos_dmg.sh` builds separate Apple Silicon and Intel DMGs. CI artifacts use ad-hoc signing. See the [macOS release tool](Tools/MacRelease/README.md) for Developer ID signing and notarization.

[Builds for this fork](https://github.com/Ultraw/MeloX/actions) · [Release guide](.github/RELEASING.md)

## Layout

- `MeloXDesktop/`: native desktop UI, playback, online services and settings.
- `MeloXShared/`: library persistence and scanning, artwork, local lyrics and download naming.
- `MeloXLocalization/`: Chinese and English resources.
- `Tests/`, `Tools/`: validation and macOS packaging.
- `vendor/AudioStreaming/`: audio playback dependency.

## Planned

NetEase favorites synchronization, safe tag writeback, previewed file organization and classic Cover Flow remain planned work. See the [roadmap](docs/LOCAL_LIBRARY_ROADMAP.md).

## Credits and licenses

Based on [youshen2/MeloX](https://github.com/youshen2/MeloX), retaining the original authors' and contributors' credits. The main code is licensed under [GPLv3](LICENSE).

The [PV Tool](https://github.com/DanteAlighieri13210914/pv-tool) port retains its separate [non-commercial license](MeloXDesktop/Resources/PVTool/PVTool-LICENSE.txt), [notice](MeloXDesktop/Resources/PVTool/PVTool-NOTICE.txt) and [commercial licensing terms](MeloXDesktop/Resources/PVTool/PVTool-COMMERCIAL.md). BeatNet retains its [model attribution and conversion notice](MeloXDesktop/Resources/Models/BeatNet/BeatNet-NOTICE.md). Audio fingerprinting and other third-party resources retain their bundled licenses.

This is an unofficial client and is not affiliated with or authorized by NetEase Cloud Music.
