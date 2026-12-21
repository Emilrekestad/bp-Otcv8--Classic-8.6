#!/usr/bin/env python3
"""Split Tibia.spr into small files the browser client downloads as it needs them.

    split_spr.py <Tibia.spr> <index file> <output folder> [sprites per chunk]

The index file goes into the data package in place of Tibia.spr. Every chunk is
a small sprite table: one u32 offset per sprite (0 = empty), then the sprites as
they are in the .spr. Each chunk is stored gzipped (<number>.spr.gz) for
nginx's `gzip_static on`.
"""
import gzip
import os
import struct
import sys
from concurrent.futures import ProcessPoolExecutor

SPR, CHUNK, OUT = None, 0, None


def write_chunk(job):
    number, offsets = job
    table, body = [], bytearray()
    with open(SPR, "rb") as spr:
        for offset in offsets:
            if offset == 0:
                table.append(0)
                continue
            spr.seek(offset)
            head = spr.read(5)
            size = struct.unpack_from("<H", head, 3)[0]
            table.append(CHUNK * 4 + len(body))
            body += head + spr.read(size)
    table += [0] * (CHUNK - len(table))
    data = struct.pack("<%dI" % CHUNK, *table) + bytes(body)
    packed = gzip.compress(data, 6, mtime=0)
    with open(os.path.join(OUT, "%d.spr.gz" % number), "wb") as f:
        f.write(packed)
    return len(packed)


def setup(spr, chunk, out):
    global SPR, CHUNK, OUT
    SPR, CHUNK, OUT = spr, chunk, out


def main():
    spr, index, out = sys.argv[1:4]
    chunk = int(sys.argv[4]) if len(sys.argv) > 4 else 128
    os.makedirs(out, exist_ok=True)
    os.makedirs(os.path.dirname(os.path.abspath(index)), exist_ok=True)
    with open(spr, "rb") as f:
        signature, count = struct.unpack("<II", f.read(8))
        offsets = struct.unpack("<%dI" % count, f.read(4 * count))
    with open(index, "wb") as f:
        f.write(b"WSPR" + struct.pack("<III", signature, count, chunk))
    jobs = [(n, offsets[i:i + chunk]) for n, i in enumerate(range(0, count, chunk))]
    with ProcessPoolExecutor(initializer=setup, initargs=(spr, chunk, out)) as pool:
        sizes = list(pool.map(write_chunk, jobs, chunksize=32))
    print("%d sprites, %d chunks, %.1f MB, average %.1f KB, largest %.1f KB" % (
        count, len(sizes), sum(sizes) / 1e6, sum(sizes) / len(sizes) / 1e3, max(sizes) / 1e3))


if __name__ == "__main__":
    main()
