#!/usr/bin/env python3
"""Make docs/images/phone-demo.gif from the pictures phone.py took with --film.

    python3 test/phone/phone.py --film --out /tmp/phone --chrome google-chrome
    python3 test/phone/film.py /tmp/phone docs/images/phone-demo.gif

Each picture is film-NUMBER-TIME.png, its time in hundredths of a second. It is
halved in size. Only Python's own library is used.
"""
import struct
import sys
import zlib
from collections import Counter
from pathlib import Path


def read(path):
    """The pixels of a PNG as rows of (r, g, b), at half its size."""
    data, at, packed = path.read_bytes(), 8, b""
    while at < len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        if kind == b"IHDR":
            width, height, depth, colour, _, _, interlaced = struct.unpack(">IIBBBBB", data[at + 8:at + 21])
            assert depth == 8 and colour in (2, 6) and not interlaced, "Not a PNG Chrome makes"
        elif kind == b"IDAT":
            packed += data[at + 8:at + 8 + size]
        at += size + 12
    step = 3 if colour == 2 else 4
    raw, line, rows = zlib.decompress(packed), width * step, []
    before = bytearray(line)
    for y in range(height):
        how, row = raw[y * (line + 1)], bytearray(raw[y * (line + 1) + 1:(y + 1) * (line + 1)])
        if how == 1:
            for x in range(step, line):
                row[x] = (row[x] + row[x - step]) & 255
        elif how == 2:
            row = bytearray((a + b) & 255 for a, b in zip(row, before))
        elif how == 3:
            for x in range(line):
                row[x] = (row[x] + ((row[x - step] if x >= step else 0) + before[x]) // 2) & 255
        elif how == 4:
            for x in range(line):
                a, b, c = (row[x - step], before[x], before[x - step]) if x >= step else (0, before[x], 0)
                p = a + b - c
                da, db, dc = abs(p - a), abs(p - b), abs(p - c)
                row[x] = (row[x] + (a if da <= db and da <= dc else b if db <= dc else c)) & 255
        before = row
        rows.append(row)
    return [[tuple((rows[y][x + k] + rows[y][x + step + k] + rows[y + 1][x + k] + rows[y + 1][x + step + k] + 2) // 4
                   for k in range(3)) for x in range(0, line - step, 2 * step)] for y in range(0, height - 1, 2)]


def colours(pictures):
    """The 256 colours that serve PICTURES best, and a function from a colour to its place."""
    count = Counter(pixel for picture in pictures for row in picture for pixel in row)
    chosen = []
    for near in (0, 10):  # The most used, each unlike the others; then whatever is most used.
        for colour, _ in count.most_common(20000):
            if len(chosen) < 255 and colour not in chosen and (
                    not near or all(sum(abs(a - b) for a, b in zip(colour, other)) > near for other in chosen)):
                chosen.append(colour)
            if not near and len(chosen) >= 24:
                break
    places = {}

    def place(colour):
        if colour not in places:
            places[colour] = min(range(len(chosen)), key=lambda n: sum((a - b) ** 2 for a, b in zip(colour, chosen[n])))
        return places[colour]
    return chosen + [(0, 0, 0)] * (256 - len(chosen)), place


def squeeze(places):
    """PLACES, bytes, as GIF packs them (LZW, codes of 9 to 12 bits)."""
    out, held, bits = bytearray(), 0, 0

    def put(code, size):
        nonlocal held, bits
        held |= code << bits
        bits += size
        while bits >= 8:
            out.append(held & 255)
            held >>= 8
            bits -= 8
    table, size, so_far = {bytes([n]): n for n in range(256)}, 9, b""
    put(256, 9)
    for n in places:
        longer = so_far + bytes([n])
        if longer in table:
            so_far = longer
            continue
        put(table[so_far], size)
        if len(table) + 2 < 4096:
            table[longer] = len(table) + 2
            if len(table) + 2 > 1 << size and size < 12:
                size += 1
        else:
            put(256, size)
            table, size = {bytes([n]): n for n in range(256)}, 9
        so_far = bytes([n])
    put(table[so_far], size)
    put(257, size)
    if bits:
        out.append(held & 255)
    return bytes(out)


def main(folder, out):
    files = sorted(Path(folder).glob("film-*.png"))
    pictures = [read(file) for file in files]
    palette, place = colours(pictures)
    width, height = len(pictures[0][0]), len(pictures[0])
    gif = b"GIF89a" + struct.pack("<HHBBB", width, height, 0xF7, 0, 0) + bytes(c for colour in palette for c in colour)
    gif += b"\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00"  # For ever.
    shown = None
    for file, picture in zip(files, pictures):
        places = [bytes(place(pixel) for pixel in row) for row in picture]
        # Only the lines that changed.
        changed = [y for y in range(height) if shown is None or places[y] != shown[y]] or [0]
        top, end, shown = changed[0], changed[-1] + 1, places
        gif += struct.pack("<BBBBHBB", 0x21, 0xF9, 4, 4, int(file.stem.split("-")[2]), 0, 0)
        gif += struct.pack("<BHHHHBB", 0x2C, 0, top, width, end - top, 0, 8)
        packed = squeeze(b"".join(places[top:end]))
        for at in range(0, len(packed), 255):
            gif += bytes([len(packed[at:at + 255])]) + packed[at:at + 255]
        gif += b"\0"
    Path(out).write_bytes(gif + b"\x3b")
    print("%s: %d pictures, %d KB" % (out, len(files), len(gif) // 1024))


if __name__ == "__main__":
    main(*sys.argv[1:])
