#!/usr/bin/env python3
"""Reference order book for one symbol, matching itch_book.sv.

This models the same finite structures the RTL has, not an idealized
book: the same direct-mapped order table, the same ladder bounds, the
same rules for dropping a message it cannot represent. An idealized
model would diverge wherever the hardware hit a limit and the diff
would say nothing about whether the RTL is correct.

Prints one line per completed update, the same format itch_book_file_tb
prints, so the two can be compared.
"""
import sys
from itch_ref import be

TARGET = 8162  # UN
ORDER_IDX_BITS = 13
LADDER_BITS = 12
PRICE_BASE = 500000
PRICE_TICK = 100
NLEVELS = 5

LEN = {
    b"S": 12, b"R": 39, b"H": 25, b"Y": 20, b"L": 26, b"V": 35, b"W": 12,
    b"K": 28, b"J": 35, b"h": 21, b"A": 36, b"F": 40, b"E": 31, b"C": 36,
    b"X": 23, b"D": 19, b"U": 35, b"P": 44, b"Q": 40, b"B": 19, b"I": 50,
    b"N": 20, b"O": 48,
}


class Book:
    def __init__(self):
        self.otab = [None] * (1 << ORDER_IDX_BITS)
        self.bid = {}
        self.ask = {}
        self.stats = dict(collision=0, unknown=0, bad_price=0, updates=0)

    def bin_of(self, price):
        if price < PRICE_BASE:
            return None
        off = price - PRICE_BASE
        if off % PRICE_TICK or off // PRICE_TICK >= (1 << LADDER_BITS):
            return None
        return off // PRICE_TICK

    def ladder(self, is_buy):
        return self.bid if is_buy else self.ask

    def apply_qty(self, is_buy, b, delta):
        lad = self.ladder(is_buy)
        q = lad.get(b, 0) + delta
        # the RTL clamps at zero rather than wrapping the subtraction
        if q <= 0:
            lad.pop(b, None)
        else:
            lad[b] = q

    def add(self, ref, is_buy, shares, price):
        b = self.bin_of(price)
        if b is None:
            self.stats["bad_price"] += 1
            return False
        slot = ref & ((1 << ORDER_IDX_BITS) - 1)
        cur = self.otab[slot]
        if cur is not None and cur[0] != ref:
            self.stats["collision"] += 1
            return False
        self.otab[slot] = (ref, is_buy, b, shares)
        self.apply_qty(is_buy, b, shares)
        return True

    def remove(self, ref, shares, whole):
        slot = ref & ((1 << ORDER_IDX_BITS) - 1)
        cur = self.otab[slot]
        if cur is None or cur[0] != ref:
            self.stats["unknown"] += 1
            return None
        oref, is_buy, b, rest = cur
        delta = rest if whole else shares
        if whole or rest <= shares:
            self.otab[slot] = None
        else:
            self.otab[slot] = (oref, is_buy, b, rest - shares)
        self.apply_qty(is_buy, b, -delta)
        return is_buy

    def levels(self):
        out = []
        for lad, rev in ((self.bid, True), (self.ask, False)):
            bins = sorted(lad.keys(), reverse=rev)[:NLEVELS]
            for i in range(NLEVELS):
                if i < len(bins):
                    out.append("%d,%d" % (PRICE_BASE + bins[i] * PRICE_TICK, lad[bins[i]]))
                else:
                    out.append("0,0")
        return "|".join(out)


def main():
    path = sys.argv[1]
    src = sys.stdin.buffer if path == "-" else open(path, "rb")
    out = sys.stdout
    book = Book()
    buf = b""

    while True:
        chunk = src.read(1 << 20)
        if not chunk:
            break
        buf += chunk
        i = 0
        while i + 2 <= len(buf):
            n = be(buf[i:i + 2])
            if i + 2 + n > len(buf):
                break
            m = buf[i + 2:i + 2 + n]
            i += 2 + n

            t = m[:1]
            if be(m[1:3]) != TARGET:
                continue

            done = False
            if t in (b"A", b"F"):
                done = book.add(be(m[11:19]), m[19:20] == b"B", be(m[20:24]), be(m[32:36]))
            elif t in (b"E", b"C"):
                done = book.remove(be(m[11:19]), be(m[19:23]), False) is not None
            elif t == b"X":
                done = book.remove(be(m[11:19]), be(m[19:23]), False) is not None
            elif t == b"D":
                done = book.remove(be(m[11:19]), 0, True) is not None
            elif t == b"U":
                side = book.remove(be(m[11:19]), 0, True)
                if side is not None:
                    done = book.add(be(m[19:27]), side, be(m[27:31]), be(m[31:35]))

            if done:
                book.stats["updates"] += 1
                out.write(book.levels() + "\n")

        buf = buf[i:]

    s = book.stats
    sys.stderr.write("locate %d: %d updates, %d collision, %d unknown_ref, %d bad_price\n" %
                     (TARGET, s["updates"], s["collision"], s["unknown"], s["bad_price"]))


if __name__ == "__main__":
    main()
