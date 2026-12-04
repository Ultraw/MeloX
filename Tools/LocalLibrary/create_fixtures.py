"""Generate disposable audio and covers. No user's music is read or copied."""
from pathlib import Path
import argparse
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("destination", type=Path)
parser.add_argument("--wall", action="store_true", help="Generate a clearly labelled, multi-album UI fixture")
args = parser.parse_args()
root = args.destination.resolve()
root.mkdir(parents=True, exist_ok=True)

def ffmpeg(*arguments):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *map(str, arguments)], check=True)

def cover(directory, filename, color, second=None):
    source = f"gradients=s=600x600:c0={color}:c1={second or color}"
    ffmpeg("-f", "lavfi", "-i", source, "-frames:v", "1", directory / filename)

def audio(path, *, title="Track Two", artist="Solo Artist", album="Shared Album", album_artist="Various Artists", number=2, disc=2, year=2004, genre="Jazz", duration=2, codec=None):
    arguments = ["-f", "lavfi", "-i", f"sine=frequency=440:duration={duration}", "-af", "volume=0.001",
                 "-metadata", f"title={title}", "-metadata", f"artist={artist}", "-metadata", f"album={album}",
                 "-metadata", f"album_artist={album_artist}", "-metadata", f"track={number}/12",
                 "-metadata", f"disc={disc}/3", "-metadata", f"date={year}", "-metadata", f"genre={genre}",
                 "-metadata", "lyrics=[00:01.00]Fixture lyrics"]
    if codec:
        arguments.extend(["-c:a", codec])
    if path.suffix == ".flac" or codec == "alac":
        arguments.extend(["-sample_fmt", "s16"])
    if path.suffix == ".mp3":
        arguments.extend(["-id3v2_version", "3"])
    ffmpeg(*arguments, path)

if args.wall:
    albums = [
        ("演示·晨光", "示例歌手 A", "0x164a55", "0x74b9ad", 2004, "Jazz"),
        ("演示·夜航", "示例歌手 A", "0x151d42", "0xb96f64", 2010, "Ambient"),
        ("演示·城市回声", "示例歌手 B", "0x7c352e", "0xdeb37b", 2020, "Pop"),
        ("演示·合辑", "Various Artists", "0x395134", "0xc7ce78", 2024, "Jazz"),
    ]
    for album, album_artist, c0, c1, year, genre in albums:
        directory = root / album
        directory.mkdir(exist_ok=True)
        cover(directory, "cover.jpg", c0, c1)
        for number in range(1, 4):
            artist = ("示例歌手 A" if number % 2 else "示例歌手 B") if album_artist == "Various Artists" else album_artist
            audio(directory / f"{number:02}.mp3", title=f"演示曲目 {number:02}", artist=artist, album=album,
                  album_artist=album_artist, number=number, disc=1, year=year, genre=genre, duration=30)
else:
    cover(root, "cover.jpg", "0x1a5760")
    cover(root, "replacement.jpg", "0x94513f")
    for extension in ("mp3", "m4a", "flac"):
        audio(root / f"tagged.{extension}")
        ffmpeg("-i", root / f"tagged.{extension}", "-i", root / "replacement.jpg",
               "-map", "0:a", "-map", "1:v", "-c", "copy", "-disposition:v:0", "attached_pic",
               root / f"embedded.{extension}")
    audio(root / "alac.m4a", codec="alac")
    ffmpeg("-i", root / "alac.m4a", "-i", root / "replacement.jpg",
           "-map", "0:a", "-map", "1:v", "-c", "copy", "-disposition:v:0", "attached_pic",
           root / "embedded-alac.m4a")
print(root)
