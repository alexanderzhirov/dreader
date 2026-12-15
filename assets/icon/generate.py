#!/usr/bin/env python3
"""Generate PocketBook launcher icons from dreader.svg (development only).

Requires rsvg-convert and ImageMagick. Output is deliberately a Windows BMP
with a 40-byte info header, an identity grayscale palette and no compression.
The focused version reverses pixel intensity, not its palette.
"""
from pathlib import Path
import shutil
import struct
import subprocess

HERE = Path(__file__).resolve().parent
SIZE = 106


def write_bitmap(path, grayscale):
    stride = (SIZE + 3) & ~3
    palette = bytes(v for i in range(256) for v in (i, i, i, 0))
    pixels = b"".join(
        grayscale[row * SIZE:(row + 1) * SIZE] + bytes(stride - SIZE)
        for row in reversed(range(SIZE))
    )
    offset = 14 + 40 + len(palette)
    file_header = struct.pack("<2sIHHI", b"BM", offset + len(pixels), 0, 0, offset)
    info_header = struct.pack(
        "<IiiHHIIiiII", 40, SIZE, SIZE, 1, 8, 0, len(pixels), 0, 0, 256, 0
    )
    path.write_bytes(file_header + info_header + palette + pixels)


def main():
    convert = shutil.which("magick") or shutil.which("convert")
    if not convert:
        raise SystemExit("ImageMagick is required to generate icons")
    png = subprocess.check_output(["rsvg-convert", str(HERE / "dreader.svg")])
    pixels = subprocess.check_output(
        [convert, "png:-", "-alpha", "off", "-colorspace", "Gray",
         "-depth", "8", "gray:-"], input=png
    )
    if len(pixels) != SIZE * SIZE:
        raise SystemExit("Icon raster is not 106×106 8-bit grayscale")
    write_bitmap(HERE / "dreader.bmp", pixels)
    write_bitmap(HERE / "dreader_f.bmp", bytes(255 - p for p in pixels))


if __name__ == "__main__":
    main()
