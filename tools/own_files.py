#!/usr/bin/env python3
"""Makes an album of silent files with tags and a cover, to look at how the app lays on somebody's own files:
own_files.py FOLDER mp3|wav [TITLES] [SECONDS]"""
import os, struct, sys, zlib


def frame(name, text):
    body = b"\1" + text.encode("utf-16")
    return name.encode() + struct.pack(">IH", len(body), 0) + body


def cover(n=600):
    rows = b"".join(b"\0" + b"".join(bytes((230, 120 + y * 90 // n, 40) if (x // 60 + y // 60) % 2 else (30, 60, 110)) for x in range(n)) for y in range(n))
    part = lambda k, d: struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d))
    return b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b"")


def tag(i, n, picture):
    face = b"\0image/png\0\3\0" + picture
    body = frame("TIT2", f"Lied Nummer {i}") + frame("TPE1", "Die Prüfer") + frame("TALB", "Größere Töne") + frame("TRCK", f"{i}/{n}") + frame("TYER", "1979") + b"APIC" + struct.pack(">IH", len(face), 0) + face
    size = len(body)
    return b"ID3\3\0\0" + bytes((size >> s) & 127 for s in (21, 14, 7, 0)) + body


def main():
    folder, kind = sys.argv[1:3]
    n, secs = int(sys.argv[3]) if len(sys.argv) > 3 else 9, int(sys.argv[4]) if len(sys.argv) > 4 else 200
    os.makedirs(folder, exist_ok=True)
    picture = cover()
    for i in range(1, n + 1):
        t = tag(i, n, picture)
        # the names go against the order on purpose
        with open(os.path.join(folder, f"{chr(64 + n + 1 - i)}.{kind}"), "wb") as f:
            if kind == "mp3":
                f.write(t + (b"\xff\xfb\x94\x00" + bytes(380)) * (secs * 48000 // 1152))
            else:
                sound = bytes(secs * 48000 * 2)
                parts = b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, 48000, 96000, 2, 16) + b"data" + struct.pack("<I", len(sound)) + sound + b"id3 " + struct.pack("<I", len(t)) + t + b"\0" * (len(t) % 2)
                f.write(b"RIFF" + struct.pack("<I", len(parts)) + parts)


main()
