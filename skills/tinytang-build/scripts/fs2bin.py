#!/usr/bin/env python3
"""Convert an apicula ASCII bitstream (.fs) to the raw .bin TinyTang's tangload takes.

    fs2bin.py <input.fs> <output.bin>

gowin_pack writes the configuration stream as '0'/'1' characters with a newline
after each frame.  tangload sends the file's bytes straight to the JTAG
programmer, so it needs the same bits packed eight to a byte, MSB first, with
the line breaks removed.  There is no header or trailer to add.
"""
import hashlib
import sys


def convert(src, dst):
    data = open(src, "rb").read()
    stray = set(data) - {0x30, 0x31, 0x0A, 0x0D}
    if stray:
        raise SystemExit(f"{src}: not an ASCII bitstream (bytes {sorted(stray)[:8]})")
    bits = [c & 1 for c in data if c in (0x30, 0x31)]
    if len(bits) % 8:
        raise SystemExit(f"{src}: {len(bits)} bits is not a whole number of bytes")
    out = bytearray(len(bits) // 8)
    for i in range(len(out)):
        v = 0
        for b in bits[i * 8:i * 8 + 8]:
            v = (v << 1) | b
        out[i] = v
    open(dst, "wb").write(out)
    return out


def main():
    if len(sys.argv) != 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    out = convert(sys.argv[1], sys.argv[2])
    print(f"{sys.argv[2]}: {len(out)} bytes, sha256 {hashlib.sha256(out).hexdigest()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
