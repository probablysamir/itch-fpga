#!/usr/bin/env python3
"""Cut two length-prefixed slices out of a NASDAQ ITCH daily file.

The file opens with a System Event and ~8,900 Stock Directory messages;
real order traffic does not start until roughly 6.8 MB in. One slice
from each region is needed to exercise both the skip path and the
decode path. Slices are cut on message boundaries so the length prefix
stays meaningful.

  open.itch   S, R, H, Y, L: everything the parser steps over
  trade.itch  A, D, X, U, E: everything it decodes

Streams the local gzip if it has been downloaded, otherwise the URL.
"""
import os, sys, zlib, urllib.request

URL = "https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH/12302019.NASDAQ_ITCH50.gz"
LOCAL = "full.itch.gz"
OPEN_BYTES = 1_000_000
TRADE_FROM = 6_800_000
TRADE_BYTES = 1_000_000


def records():
    """Yield one length-prefixed record at a time from the daily file."""
    d = zlib.decompressobj(16 + zlib.MAX_WBITS)
    if os.path.exists(LOCAL):
        src = open(LOCAL, "rb")
    else:
        req = urllib.request.Request(URL, headers={"User-Agent": "itch-fpga/slice"})
        src = urllib.request.urlopen(req)

    with src as r:
        buf = b""
        while True:
            chunk = r.read(1 << 20)
            if not chunk:
                return
            buf += d.decompress(chunk)
            i = 0
            while i + 2 <= len(buf):
                n = int.from_bytes(buf[i:i + 2], "big")
                if i + 2 + n > len(buf):
                    break
                yield buf[i:i + 2 + n]
                i += 2 + n
            buf = buf[i:]


def two_slices():
    open_buf, trade_buf = bytearray(), bytearray()
    pos = 0
    for rec in records():
        if len(open_buf) < OPEN_BYTES:
            open_buf += rec
        if pos >= TRADE_FROM and len(trade_buf) < TRADE_BYTES:
            trade_buf += rec
        pos += len(rec)
        if len(trade_buf) >= TRADE_BYTES:
            break

    for name, data in (("open.itch", open_buf), ("trade.itch", trade_buf)):
        open(name, "wb").write(data)
        print(f"{name}: {len(data):,} bytes")


if __name__ == "__main__":
    two_slices()
