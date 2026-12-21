#!/usr/bin/env python3
"""Make data.zip for the browser client.

    package_data.py <client folder> <things folder> <data.zip>

The things folder holds 860/Tibia.dat, 860/Tibia.otfi and the small 860/Tibia.spr
index that split_spr.py writes. The updater and the test modules stay out: the
page always loads the newest build.

Everybody waits for this file before the first picture, so big pictures are
saved with 256 colours (about a third of the size, the window art is untouched).
"""
import io
import os
import sys
import zipfile

from PIL import Image

SKIP_MODULES = {"updater", "crash_reporter", "test_html", "test_rmlui", "test_rmlui2"}


BIG_PICTURE = 60 * 1024


def content(path):
    with open(path, "rb") as f:
        data = f.read()
    if not path.endswith(".png") or len(data) < BIG_PICTURE:
        return data
    picture = Image.open(io.BytesIO(data))
    if picture.mode not in ("RGB", "RGBA"):
        return data
    small = io.BytesIO()
    if picture.mode == "RGBA" and picture.getextrema()[3][0] == 255:
        picture = picture.convert("RGB")
    method = Image.Quantize.FASTOCTREE if picture.mode == "RGBA" else Image.Quantize.MEDIANCUT
    picture.quantize(256, method=method, dither=Image.Dither.FLOYDSTEINBERG).save(small, "PNG", optimize=True)
    return min(data, small.getvalue(), key=len)


def files(client, things):
    yield os.path.join(client, "init.lua"), "init.lua"
    for root in ("data", "modules"):
        for folder, dirs, names in os.walk(os.path.join(client, root)):
            relative = os.path.relpath(folder, client).replace(os.sep, "/")
            if relative == "data":
                dirs[:] = [d for d in dirs if d != "things"]
            if relative == "modules":
                dirs[:] = [d for d in dirs if d not in SKIP_MODULES]
            for name in names:
                yield os.path.join(folder, name), relative + "/" + name
    for folder, _, names in os.walk(things):
        relative = os.path.relpath(folder, things).replace(os.sep, "/")
        for name in names:
            yield os.path.join(folder, name), "data/things/%s/%s" % (relative, name)


def main():
    client, things, out = sys.argv[1:4]
    count = 0
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for path, name in sorted(files(client, things), key=lambda f: f[1]):
            info = zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0))  # same input, same zip
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, content(path))
            count += 1
    print("%d files, %.1f MB" % (count, os.path.getsize(out) / 1e6))


if __name__ == "__main__":
    main()
