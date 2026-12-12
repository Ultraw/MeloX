#!/usr/bin/env python3
"""Measure a candidate with a private clone of the installed player's real local library."""
import argparse
import contextlib
import csv
import datetime
import fcntl
import json
import os
from pathlib import Path
import plistlib
import shutil
import sqlite3
import statistics
import subprocess
import tempfile
from urllib.parse import unquote, urlparse

ROOT = Path(__file__).resolve().parents[2]
BUNDLE_ID = "local.megatron.MeloX.realcheck"
LIVE_ID = "azki.moye.MeloX.desktop"
CONTAINERS = Path.home() / "Library/Containers"
LIVE_DATA = CONTAINERS / LIVE_ID / "Data/Library"
LIVE_SUPPORT = LIVE_DATA / "Application Support"
TEST_SUPPORT = CONTAINERS / BUNDLE_ID / "Data/Library/Application Support"
OUT = ROOT / "build/actual-library-check"


def file_path(uri):
    parsed = urlparse(uri)
    if parsed.scheme != "file" or parsed.netloc not in ("", "localhost"):
        raise ValueError("Expected a local resource URL")
    return Path(unquote(parsed.path)).resolve(strict=False)


def inside(path, root):
    if not path.is_relative_to(root.resolve()):
        raise ValueError("Resource escapes the selected library root")
    return path


def isolated_inputs(resources, scratch):
    # Persist only playback and explicitly selected presentation settings.
    prefs = LIVE_DATA / "Preferences" / (LIVE_ID + ".plist")
    live_settings = plistlib.loads(prefs.read_bytes())
    queue = json.loads(live_settings["player.playbackSnapshot"])
    keys = ("localLibrary.v2.columnBrowser", "localLibrary.v2.columns", "localLibrary.v2.songs.ascending",
            "musicQuality", "spatialAudioMode", "systemNowPlayingLyricsEnabled")
    settings = {key: live_settings[key] for key in keys if key in live_settings}
    (resources / "browse-settings.plist").write_bytes(plistlib.dumps(settings))
    frame = str(live_settings.get("NSWindow Frame main", "")).split()
    if len(frame) < 4:
        raise ValueError("Cannot determine the installed main window size")
    width, height = map(float, frame[2:4])
    if not (320 <= width <= 16384 and 240 <= height <= 16384):
        raise ValueError("Invalid installed main window size")
    (resources / "window-size.json").write_text(json.dumps([width, height]))
    del live_settings
    songs = queue["queue"]
    # Use a reproducible section of the copied, shuffled queue with at least
    # ten minutes ahead of it, irrespective of the live player's current clock.
    order = queue["shuffledOrder"] if queue["isShuffled"] else list(range(len(songs)))
    start = next((position for position in range(1, len(order))
                  if (songs[order[position]].get("al") or {}).get("picUrl")), 0)
    if sum(songs[i].get("dt", 0) for i in order[start:]) < 660_000:
        start = 0
    if sum(songs[i].get("dt", 0) for i in order[start:]) < 660_000:
        raise ValueError("Copied queue is too short for ten minutes without changing repeat mode")
    # Keep the full copied queue. Copy only the audio needed for this bounded run.
    wanted = set()
    remaining_ms = 780_000
    for index in order[start:]:
        wanted.add(songs[index]["id"])
        remaining_ms -= songs[index].get("dt", 0)
        if remaining_ms <= 0:
            break
    if not songs or any(i >= 0 for i in wanted):
        raise ValueError("Fixture needs an entirely local playback queue")
    media = resources / "Media"
    images = resources / "Artwork"
    media.mkdir()
    images.mkdir()
    src_lib = LIVE_SUPPORT / "LocalMusic/.library"
    db_path = scratch / "Library.store"
    with contextlib.closing(sqlite3.connect((src_lib / "Library.store").as_uri() + "?mode=ro",
                                            uri=True)) as live, contextlib.closing(sqlite3.connect(db_path)) as db:
        live.execute("PRAGMA query_only=ON")
        live.backup(db)
        folders = {}
        for pk, folder_id, url in db.execute("SELECT Z_PK,ZID,ZFILEURL FROM ZFOLDERRECORD").fetchall():
            folder = media / folder_id.hex()
            folder.mkdir()
            folders[folder_id] = file_path(url), folder
            # Managed copies have no security-scoped bookmarks. No live folder is opened by the app.
            db.execute("UPDATE ZFOLDERRECORD SET ZFILEURL=?,ZBOOKMARKDATA=NULL,ZKIND='managed',ZISREADONLY=1 "
                       "WHERE Z_PK=?", (folder.as_uri() + "/", pk))
        art_map = {}

        def copy_art(uri):
            if not uri or uri in art_map:
                return art_map.get(uri)
            src = file_path(uri)
            # Allow only the artwork directory and the actual registered music directories.
            if not any(src.is_relative_to(root) for root in [src_lib.resolve()] + [x[0] for x in folders.values()]):
                raise ValueError("Unexpected external artwork path")
            if not src.is_file():
                raise FileNotFoundError("Artwork referenced by the real library is unavailable")
            dst = images / (str(len(art_map)) + src.suffix)
            shutil.copyfile(src, dst)
            art_map[uri] = dst.as_uri()
            return art_map[uri]

        found = set()
        tracks = db.execute("SELECT Z_PK,ZPLAYBACKID,ZFOLDERID,ZRELATIVEPATH,ZFILEURL,ZARTWORKURL,"
                            "ZCUSTOMARTWORKURL,ZMETADATAVERSION FROM ZTRACKRECORD").fetchall()
        if not tracks or any(t[-1] == 0 for t in tracks):
            raise RuntimeError("Cannot benchmark a partial catalog that requires a metadata rescan")
        for pk, song_id, folder_id, rel, url, art, custom, _ in tracks:
            src_root, dst_root = folders[folder_id]
            rel = Path(rel)
            if rel.is_absolute() or ".." in rel.parts:
                raise ValueError("Unexpected relative path in track")
            dst = dst_root / rel
            identity = None
            if song_id in wanted:
                src = inside(file_path(url), src_root)
                dst.parent.mkdir(exist_ok=True, parents=True)
                shutil.copy2(src, dst)
                stat = dst.stat()
                identity = f"{stat.st_dev}:{stat.st_ino}"
                lrc = src.with_suffix(".lrc")
                if lrc.is_file():
                    shutil.copy2(inside(lrc.resolve(), src_root), dst.with_suffix(".lrc"))
                found.add(song_id)
            db.execute("UPDATE ZTRACKRECORD SET ZFILEURL=?,ZFILEIDENTITY=?,ZARTWORKURL=?,ZCUSTOMARTWORKURL=? "
                       "WHERE Z_PK=?", (dst.as_uri(), identity, copy_art(art), copy_art(custom), pk))
        if wanted != found:
            raise ValueError("Some queued songs could not be resolved in the real catalog")
        if db.execute("SELECT ZDATA FROM ZUSERCONTENTRECORD").fetchone():
            for (blob,) in db.execute("SELECT ZDATA FROM ZUSERCONTENTRECORD"):
                if json.loads(blob).get("pendingTrash"):
                    raise RuntimeError("Wait until pending file operations are complete")
        db.commit()
        db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        db.execute("PRAGMA journal_mode=DELETE")
    for song in songs:
        image = (song.get("al") or {}).get("picUrl")
        if image and image.startswith("file:"):
            song["al"]["picUrl"] = copy_art(image)
    queue["volume"] = 0
    queue["currentIndex"] = order[start]
    queue["progress"] = 0
    (resources / "queue.json").write_text(json.dumps(queue, ensure_ascii=False))
    (resources / "track-count").write_text(str(len(tracks)))
    return db_path, len(tracks), len(songs), len(art_map)


def launch(binary, args, report, result_log, timeout, env):
    timed_out = False
    with result_log.open("w") as stream:
        with subprocess.Popen([str(binary), "--verify-background-playback", *args],
                              env=env, stdout=stream, stderr=subprocess.STDOUT) as child:
            try:
                child.wait(timeout=timeout)
            except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
                child.terminate()
                try:
                    child.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
                if isinstance(exc, KeyboardInterrupt):
                    raise
                timed_out = True
    try:
        result = json.loads(report.read_text())
    except (OSError, ValueError):
        result = {}
    if result.get("pid") != child.pid:
        result = {"pid": child.pid}
    if timed_out or child.returncode != 0 or result.get("status") not in {"prepared", "passed", "failed"}:
        reason = "no fresh terminal report"
        if timed_out:
            reason = f"timeout after {timeout} seconds"
        elif child.returncode != 0:
            reason = f"process exit code {child.returncode}"
        message = f"Candidate PID {child.pid} failed: {reason}. Log: {result_log}"
        result.update(status="failed", exitCode=child.returncode, error=message, log=str(result_log))
        failure = json.dumps(result, ensure_ascii=False, indent=2)
        (result_log.parent / "report.json").write_text(failure)
        if report.parent.is_dir():
            temp = report.with_suffix(".tmp")
            temp.write_text(failure)
            temp.replace(report)
        raise RuntimeError(message)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-app", type=Path, required=True)
    parser.add_argument("--smoke", action="store_true", help="20-second diagnostic, does not qualify for install")
    parser.add_argument("--plain-browse", action="store_true", help="Control case without explicit accessibility queries")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    with (OUT / "session.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with tempfile.TemporaryDirectory(dir=OUT, prefix="private-input-") as name:
            scratch = Path(name)
            app = scratch / "Actual Library Check.app"
            subprocess.run(["ditto", str(args.source_app), str(app)], check=True)
            plist = app / "Contents/Info.plist"
            info = plistlib.loads(plist.read_bytes())
            info.update(CFBundleIdentifier=BUNDLE_ID, CFBundleName="MeloX Actual Library Check",
                        CFBundleDisplayName="MeloX 实际曲库验收（静音）")
            plist.write_bytes(plistlib.dumps(info))
            resources = app / "Contents/Resources/ActualLibraryCheck"
            resources.mkdir()
            db, count, queue_count, art_count = isolated_inputs(resources, scratch)
            # Local decoding and the app's own files need no music-directory,
            # network, microphone, download or user-selected-file entitlement.
            entitlements = scratch / "test.entitlements"
            entitlements.write_bytes(plistlib.dumps({"com.apple.security.app-sandbox": True}))
            subprocess.run(["codesign", "--force", "--deep", "--sign", "-", "--entitlements", str(entitlements),
                            str(app)], check=True)
            subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
            binary = app / "Contents/MacOS" / info["CFBundleExecutable"]
            env = dict(os.environ)
            env.update(info.get("LSEnvironment", {}))
            dest = OUT / datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
            dest.mkdir()
            report = TEST_SUPPORT / "actual-library-report.json"
            prepared = launch(binary, ["--prepare-real-container"], report, dest/"prepare.log", 60, env)
            if prepared.get("status") != "prepared":
                raise RuntimeError("Real-check sandbox was not initialized")
            library = TEST_SUPPORT / "LocalMusic"
            if library.exists():
                if not (library / ".actual-library-fixture").is_file():
                    raise RuntimeError("Refusing to replace an unmarked directory")
                shutil.rmtree(library)
            (library / ".library").mkdir(parents=True)
            (library / ".actual-library-fixture").touch()
            try:
                shutil.copyfile(db, library / ".library/Library.store")
                print(f"Testing {count} real catalog rows, {queue_count} real songs, {art_count} art files; {dest}", flush=True)
                check_args = [] if args.plain_browse else ["--accessibility-browse"]
                if args.smoke:
                    check_args.append("--smoke")
                result = launch(binary, check_args, report, dest/"runtime.log",
                                150 if args.smoke else 780, env)
                result.update(bundleVersion=info["CFBundleVersion"], smoke=args.smoke,
                              libraryRows=count, queueCount=queue_count, artworkFiles=art_count,
                              accessibilityBrowse=not args.plain_browse)
                samples = TEST_SUPPORT/"actual-library-samples.csv"
                if samples.is_file() and result.get("phase") == "background":
                    shutil.copyfile(samples, dest/"samples.csv")
                    with samples.open() as stream:
                        values = [int(row["footprint_bytes"]) for row in csv.DictReader(stream)]
                    if values:
                        result.update(observedSamples=len(values), observedMaxBytes=max(values), minimumBytes=min(values),
                                      medianBytes=statistics.median(values))
                (dest/"report.json").write_text(json.dumps(result, ensure_ascii=False, indent=2))
                print(json.dumps(result, ensure_ascii=False, indent=2), flush=True)
                return 0 if result["status"] == "passed" else 1
            finally:
                shutil.rmtree(library)


if __name__ == "__main__":
    raise SystemExit(main())
