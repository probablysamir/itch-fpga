#!/usr/bin/env python3
"""Reference decoder for the message types itch_parser handles.

Reads a length-prefixed ITCH stream (the NASDAQ daily file format) and
writes one pipe-separated line per decoded message. The SystemVerilog
testbench prints the same format, so the two can be diffed directly.
"""
import struct, sys

LEN = {
    b"S": 12, b"R": 39, b"H": 25, b"Y": 20, b"L": 26, b"V": 35, b"W": 12,
    b"K": 28, b"J": 35, b"h": 21, b"A": 36, b"F": 40, b"E": 31, b"C": 36,
    b"X": 23, b"D": 19, b"U": 35, b"P": 44, b"Q": 40, b"B": 19, b"I": 50,
    b"N": 20, b"O": 48,
}


def be(b):
    return int.from_bytes(b, "big")


def decode(m):
    """m is one message including its type byte, prefix already stripped."""
    t = m[:1]
    loc, trk = be(m[1:3]), be(m[3:5])
    ts, ref = be(m[5:11]), be(m[11:19])
    head = (loc, trk, ts, ref)
    txt = lambda s: s.decode("latin1")

    if t in (b"A", b"F"):
        line = "%s|%d|%d|%d|%d|%s|%d|%s|%d" % (
            txt(t), *head, txt(m[19:20]), be(m[20:24]), txt(m[24:32]), be(m[32:36]))
        return line + ("|%s" % txt(m[36:40]) if t == b"F" else "")
    if t in (b"E", b"C"):
        line = "%s|%d|%d|%d|%d|%d|%d" % (txt(t), *head, be(m[19:23]), be(m[23:31]))
        return line + ("|%s|%d" % (txt(m[31:32]), be(m[32:36])) if t == b"C" else "")
    if t == b"X":
        return "X|%d|%d|%d|%d|%d" % (*head, be(m[19:23]))
    if t == b"D":
        return "D|%d|%d|%d|%d" % head
    if t == b"U":
        return "U|%d|%d|%d|%d|%d|%d|%d" % (
            *head, be(m[19:27]), be(m[27:31]), be(m[31:35]))
    if t == b"P":
        return "P|%d|%d|%d|%d|%s|%d|%s|%d|%d" % (
            *head, txt(m[19:20]), be(m[20:24]), txt(m[24:32]),
            be(m[32:36]), be(m[36:44]))
    if t == b"Q":
        # no order reference, and shares is 8 bytes here
        return "Q|%d|%d|%d|%d|%s|%d|%d|%s" % (
            loc, trk, ts, be(m[11:19]), txt(m[19:27]), be(m[27:31]),
            be(m[31:39]), txt(m[39:40]))
    return None


def main():
    # streamed rather than slurped, so a full session can be piped in
    # from zcat without holding 12 GB in memory
    path = sys.argv[1]
    src = sys.stdin.buffer if path == "-" else open(path, "rb")
    out = sys.stdout
    buf = b""
    pos, n_msg, n_dec = 0, 0, 0
    seen = {}

    while True:
        chunk = src.read(1 << 20)
        if not chunk:
            break
        buf += chunk

        i = 0
        while i + 2 <= len(buf):
            n = be(buf[i:i + 2])
            if i + 2 + n > len(buf):
                break  # message split across chunks, wait for more
            m = buf[i + 2:i + 2 + n]
            n_msg += 1

            exp = LEN.get(m[:1])
            if exp is not None and exp != n:
                sys.stderr.write("length mismatch at %d: %r prefix=%d table=%d\n"
                                 % (pos + i, m[:1], n, exp))

            line = decode(m)
            if line:
                out.write(line + "\n")
                n_dec += 1
                seen[m[:1]] = seen.get(m[:1], 0) + 1
            i += 2 + n

        buf = buf[i:]
        pos += i

    tally = " ".join("%s=%d" % (t.decode(), c) for t, c in sorted(seen.items()))
    sys.stderr.write("%d messages, %d decoded (%s)\n" % (n_msg, n_dec, tally))


if __name__ == "__main__":
    main()
