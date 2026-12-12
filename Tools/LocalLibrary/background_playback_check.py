#!/usr/bin/env python3
"""Build a disposable, sandboxed acceptance app; never open the user's queue."""
import argparse
import json
import os
import pathlib
import plistlib
import shutil
import subprocess
import wave

ROOT = pathlib.Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument('--audio-only', action='store_true')
parser.add_argument('--source-app', type=pathlib.Path)
parser.add_argument('--review-ui', action='store_true')
parser.add_argument('--cycle-library', action='store_true')
parser.add_argument('--immediate-heap-reclaim', action='store_true')
args = parser.parse_args()
out = ROOT / 'build/background-playback'
app = out / 'MeloX Background Check.app'
source = args.source_app or ROOT / 'build/local-install-20261204/DerivedData/Build/Products/Release/MeloX Desktop.app'
subprocess.run(['ditto', str(source), str(app)], check=True)
info = app / 'Contents/Info.plist'
data = plistlib.loads(info.read_bytes())
data['CFBundleIdentifier'] = 'local.megatron.MeloX.memorycheck'
data['CFBundleName'] = 'MeloX Background Check'
data['CFBundleDisplayName'] = 'MeloX 内存验收（静音）'
if args.immediate_heap_reclaim:
    data.setdefault('LSEnvironment', {})['MallocLargeCache'] = '0'
info.write_bytes(plistlib.dumps(data))
fixtures = app / 'Contents/Resources/MemoryFixtures'
fixtures.mkdir(exist_ok=True)
for index in range(1957):
    name = f'Playback{index}' if index < 2 else f'Track{index:04d}'
    path = fixtures / (name + '.wav')
    if path.exists():
        if index >= 2:
            continue
        with wave.open(str(path)) as existing:
            if existing.getnframes() == 44100 * 20:
                continue
    with wave.open(str(path), 'wb') as audio:
        audio.setnchannels(2)
        audio.setsampwidth(2)
        audio.setframerate(44100)
        # Silent PCM exercises decoding/output without mixing audible test audio
        # into the user's active playback. Small library entries remain valid WAV.
        frames = 44100 * 20 if index < 2 else 2205
        audio.writeframes(b'\0' * (frames * 4))
subprocess.run(['codesign', '--force', '--deep', '--sign', '-', '--entitlements',
                str(ROOT / 'MeloXDesktop/MeloXDesktop.entitlements'), str(app)], check=True)
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
report = pathlib.Path.home() / 'Library/Containers/local.megatron.MeloX.memorycheck/Data/Library/Application Support/background-playback-report.json'
command = [str(app / 'Contents/MacOS/MeloX Desktop'), '--verify-background-playback']
if args.audio_only:
    command.append('--audio-only')
if args.review_ui:
    command.append('--review-ui')
if args.cycle_library:
    command.append('--cycle-library')
suffix = 'automatic' if args.cycle_library else ('audio-only' if args.audio_only else 'optimized')
if args.immediate_heap_reclaim:
    suffix += '-immediate'
environment = os.environ.copy()
# Match Launch Services when invoking the test executable directly.
environment.update(data.get('LSEnvironment', {}))
with (out / f'{suffix}-runtime.log').open('w') as log:
    proc = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, env=environment)
    print(f'Test PID: {proc.pid}', flush=True)
    try:
        proc.wait(timeout=600 if args.review_ui else 240)
    except subprocess.TimeoutExpired:
        proc.terminate()
        proc.wait(timeout=10)
        raise
result = json.loads(report.read_text())
if result.get('pid') != proc.pid:
    raise SystemExit('No fresh report from this acceptance process; refusing stale results.')
result['bundleVersion'] = data.get('CFBundleVersion')
result['allocatorConfiguration'] = data.get('LSEnvironment', {})
background = [m['footprintBytes'] for m in result.get('measurements', [])
              if m['phase'].startswith('hidden-') or m['phase'] == 'final-background']
result['backgroundMemoryTargetMet'] = bool(background) and max(background) < 100_000_000
result['maximumBackgroundMB'] = max(background, default=0) / 1_000_000
result['maximumBackgroundMiB'] = max(background, default=0) / (1024 * 1024)
(out / f'{suffix}-report.json').write_text(json.dumps(result, indent=2))
print(json.dumps(result, indent=2), flush=True)
if result['status'] != 'passed':
    raise SystemExit(1)
if not result['backgroundMemoryTargetMet']:
    raise SystemExit(2)
