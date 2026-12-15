#!/usr/bin/env python3
"""Assemble a multi-resolution .ico from raw BGRA dumps (top-down, 32bpp).

Windows shell + tray_icon both read plain DIB entries, so we emit real
BITMAPINFOHEADER + XOR bitmap + AND mask per size instead of PNG-in-ICO.
"""
import struct
import sys
from pathlib import Path

SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]


def dib_entry(raw: bytes, s: int) -> bytes:
    stride = s * 4
    expected = stride * s
    if len(raw) != expected:
        raise SystemExit(f"size mismatch for {s}: {len(raw)} != {expected}")
    # ICO stores DIB rows bottom-up
    xor = b"".join(raw[r * stride:(r + 1) * stride] for r in range(s - 1, -1, -1))
    and_row = ((s + 31) // 32) * 4
    and_mask = b"\x00" * (and_row * s)
    bi_size_image = len(xor) + len(and_mask)
    header = struct.pack(
        "<IiiHHIIiiII",
        40,          # biSize
        s,           # biWidth
        s * 2,       # biHeight (XOR + AND)
        1,           # biPlanes
        32,          # biBitCount
        0,           # biCompression = BI_RGB
        bi_size_image,
        0, 0, 0, 0,
    )
    return header + xor + and_mask


def main() -> None:
    src = Path(sys.argv[1])
    dst = Path(sys.argv[2])
    blobs = []
    for s in SIZES:
        blobs.append((s, dib_entry((src / f"{s}.bgra").read_bytes(), s)))

    count = len(blobs)
    offset = 6 + 16 * count
    header = struct.pack("<HHH", 0, 1, count)
    entries = b""
    body = b""
    for s, blob in blobs:
        dim = 0 if s >= 256 else s
        entries += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(blob), offset)
        offset += len(blob)
        body += blob
    dst.write_bytes(header + entries + body)
    print(f"wrote {dst} ({dst.stat().st_size} bytes, {count} sizes)")


if __name__ == "__main__":
    main()
