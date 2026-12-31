"""Draws the app icon (opaque 1024x1024 PNG) with no third-party packages.
Usage: python Scripts/make_icon.py <output.png>"""
import struct
import sys
import zlib

SIZE = 1024


def rounded(x, y, x0, y0, x1, y1, r):
    if x < x0 or x > x1 or y < y0 or y > y1:
        return False
    cx = min(max(x, x0 + r), x1 - r)
    cy = min(max(y, y0 + r), y1 - r)
    return (x - cx) ** 2 + (y - cy) ** 2 <= r * r


def main(path):
    keys = []
    top, key, gap = 300, 150, 34
    for row, count in enumerate([4, 4]):
        width = count * key + (count - 1) * gap
        left = (SIZE - width) // 2
        for i in range(count):
            x0 = left + i * (key + gap)
            y0 = top + row * (key + gap)
            keys.append((x0, y0, x0 + key, y0 + key, 34))
    width = 4 * key + 3 * gap
    left = (SIZE - width) // 2
    y0 = top + 2 * (key + gap)
    keys.append((left, y0, left + width, y0 + 110, 40))

    rows = bytearray()
    for y in range(SIZE):
        rows.append(0)
        t = y / (SIZE - 1)
        bg = (int(46 + 30 * t), int(92 - 40 * t), int(246 - 40 * t))
        line = bytearray(bg * SIZE)
        for (x0, y0, x1, y1, r) in keys:
            if y0 <= y <= y1:
                for x in range(x0, x1 + 1):
                    if rounded(x, y, x0, y0, x1, y1, r):
                        line[x * 3:x * 3 + 3] = b"\xff\xff\xff"
        rows += line

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(rows), 9))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


if __name__ == "__main__":
    main(sys.argv[1])
