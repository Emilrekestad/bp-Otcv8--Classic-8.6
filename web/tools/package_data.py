#!/usr/bin/env python3
"""Make data.zip and rest.zip for the browser client.

    package_data.py <client folder> <things folder> <data.zip> [<first files>]

Everybody waits for data.zip before the first picture. rest.zip next to it holds
what only the game itself needs; the page fetches it while the player logs in.
<first files> is the list first_files.js writes: what the client opens up to the
character list. Without it everything goes into data.zip.

The things folder holds 860/Tibia.dat, 860/Tibia.otfi and the small 860/Tibia.spr
index that split_spr.py writes. The updater and the test modules stay out: the
page always loads the newest build.

Big pictures are saved with 256 colours (about a third of the size, the window
art is untouched). `pip install imagequant` first: without it they look coarser.
"""
import io
import os
import sys
import zipfile

from PIL import Image

try:
    import imagequant
except ImportError:
    imagequant = None

SKIP_MODULES = {"updater", "crash_reporter", "test_html", "test_rmlui", "test_rmlui2"}


BIG_PICTURE = 24 * 1024


def fewer_colours(picture):
    if imagequant:
        return imagequant.quantize_pil_image(picture.convert("RGBA"), dithering_level=0.8, max_colors=256)
    if picture.mode == "RGBA" and picture.getextrema()[3][0] == 255:
        picture = picture.convert("RGB")
    method = Image.Quantize.FASTOCTREE if picture.mode == "RGBA" else Image.Quantize.MEDIANCUT
    return picture.quantize(256, method=method, dither=Image.Dither.FLOYDSTEINBERG)


def content(path):
    with open(path, "rb") as f:
        data = f.read()
    # pictures for shaders hold numbers, not colours to look at
    if not path.endswith(".png") or len(data) < BIG_PICTURE or "/images/shaders/" in path:
        return data
    picture = Image.open(io.BytesIO(data))
    if picture.mode not in ("RGB", "RGBA"):
        return data
    small = io.BytesIO()
    fewer_colours(picture).save(small, "PNG", optimize=True)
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


# read by name from other files, so always there from the start
ALWAYS = (".lua", ".otmod", ".otui", ".otml", ".otfont", ".css", ".html", ".rml", ".rcss", ".frag", ".vert")


def main():
    client, things, out = sys.argv[1:4]
    first = None
    if len(sys.argv) > 4:
        with open(sys.argv[4]) as f:
            first = set(f.read().split("\n"))
    rest = os.path.join(os.path.dirname(out), "rest.zip")
    count = [0, 0]
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as now, \
            zipfile.ZipFile(rest, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as later:
        for path, name in sorted(files(client, things), key=lambda f: f[1]):
            wait = first is not None and name not in first and not name.endswith(ALWAYS)
            info = zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0))  # same input, same zip
            info.compress_type = zipfile.ZIP_DEFLATED
            (later if wait else now).writestr(info, content(path))
            count[wait] += 1
        if not count[1]:
            later.writestr(zipfile.ZipInfo("data/all.txt", (2020, 1, 1, 0, 0, 0)), "everything is in data.zip\n")
    for files_in, zipped in zip(count, (out, rest)):
        print("%s: %d files, %.1f MB" % (os.path.basename(zipped), files_in, os.path.getsize(zipped) / 1e6))


if __name__ == "__main__":
    main()
