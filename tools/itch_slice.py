#!/usr/bin/env python3
"""Cut two length-prefixed slices out of a NASDAQ ITCH daily file.

The file opens with a System Event and ~8,900 Stock Directory messages;
real order traffic does not start until roughly 6.8 MB in. One slice
from each region is needed to exercise both the skip path and the
decode path. Slices are cut on message boundaries so the length prefix
stays meaningful.

  open.itch   S, R, H, Y, L: everything the parser steps over
  trade.itch  A, D, X, U, E: everything it decodes

Streams the gzip and stops as soon as both slices are full.
"""
import sys, zlib, urllib.request

URL = "https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH/12302019.NASDAQ_ITCH50.gz"
OPEN_BYTES = 1_000_000
TRADE_FROM = 6_800_000
TRADE_BYTES = 1_000_000


def main():
    open_buf, trade_buf = bytearray(), bytearray()
    pos = 0
    buf = b""
    d = zlib.decompressobj(16 + zlib.MAX_WBITS)
    req = urllib.request.Request(URL, headers={"User-Agent": "itch-fpga/slice"})

    with urllib.request.urlopen(req) as r:
        while len(trade_buf) < TRADE_BYTES:
            chunk = r.read(1 << 20)
            if not chunk:
                break
            buf += d.decompress(chunk)

            while True:
                if len(buf) < 2:
                    break
                n = int.from_bytes(buf[:2], "big")
                if len(buf) < 2 + n:
                    break
                rec = buf[: 2 + n]

                if len(open_buf) < OPEN_BYTES:
                    open_buf += rec
                if pos >= TRADE_FROM and len(trade_buf) < TRADE_BYTES:
                    trade_buf += rec

                buf = buf[2 + n :]
                pos += 2 + n

    for name, data in (("open.itch", open_buf), ("trade.itch", trade_buf)):
        open(name, "wb").write(data)
        print(f"{name}: {len(data):,} bytes")


if __name__ == "__main__":
    main()
