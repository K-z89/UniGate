import os
import struct
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def png_rgba(size, rgba):
    raw = b""
    row = bytes(rgba) * size
    for _ in range(size):
        raw += b"\x00" + row

    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def ico(png, size):
    header = struct.pack("<HHH", 0, 1, 1)
    entry = struct.pack("<BBBBHHII", size if size < 256 else 0, size if size < 256 else 0, 0, 0, 1, 32, len(png), len(header) + 16)
    return header + entry + png


def write(path, data):
    full = os.path.join(ROOT, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "wb") as f:
        f.write(data)
    print(path)


def main():
    color = (33, 150, 243, 255)
    for folder, size in [
        ("mipmap-mdpi", 48),
        ("mipmap-hdpi", 72),
        ("mipmap-xhdpi", 96),
        ("mipmap-xxhdpi", 144),
        ("mipmap-xxxhdpi", 192),
    ]:
        write(f"app/android/app/src/main/res/{folder}/ic_launcher.png", png_rgba(size, color))
    tray = png_rgba(32, color)
    write("app/assets/tray_icon.png", tray)
    write("app/assets/tray_icon.ico", ico(tray, 32))
    write("app/windows/runner/resources/app_icon.ico", ico(png_rgba(256, color), 256))


if __name__ == "__main__":
    main()
