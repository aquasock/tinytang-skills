#!/usr/bin/env python3
"""Drive the TinyTang shell on a Tang Console 138K from the host.

TinyTang (the BL616 firmware) owns the SD card and the FPGA's JTAG, so the host
never programs the FPGA directly in this mode: it copies a bitstream to the
card with `tangput` and asks the board to load it with `tangload`.

    tang_console.py load core.bin [--name mycore]   put + verify + tangload + probe
    tang_console.py probe                           which core answers the link?
    tang_console.py put  local.bin /root/x.bin      copy to the card, verify by readback
    tang_console.py get  /root/x.bin local.bin      copy from the card
    tang_console.py run  ls /root/cores/console138k one shell command
    tang_console.py query aa000101                  raw link frame via fpgapipe
    tang_console.py query --direct aa000101         same, one-wire, on the FT2232's UART

The console is the USB CDC device TinyTang enumerates (VID:PID ffff:5454),
found automatically; --port overrides.  Needs pyserial (`pip install pyserial`).

Exit 0 on success, 1 on a board-side failure, 2 when the console is missing.
"""
import argparse
import glob
import hashlib
import os
import re
import sys
import time

try:
    import serial
    from serial.tools import list_ports
except ImportError:
    sys.exit("pyserial is missing: python3 -m pip install --user pyserial")

PROMPT = b"# "
CORE_DIR = "/root/cores/console138k"


def find_port():
    for p in list_ports.comports():
        if p.vid == 0xFFFF and p.pid == 0x5454:
            return p.device
    hits = glob.glob("/dev/serial/by-id/*ffff_5454*") + glob.glob("/dev/serial/by-id/*TinyTang*")
    return hits[0] if hits else None


class Console:
    def __init__(self, port):
        self.ser = serial.Serial(port, 115200, timeout=0.2, write_timeout=60)
        self.ser.reset_input_buffer()
        self.ser.write(b"\r\n")
        try:
            self.until(PROMPT, 3.0)
        except TimeoutError:
            pass                        # the desktop does not always redraw a prompt

    def until(self, needle, timeout):
        """Read until `needle` (bytes or compiled regex) appears; return everything read."""
        buf = b""
        end = time.time() + timeout
        while time.time() < end:
            chunk = self.ser.read(4096)
            if chunk:
                buf += chunk
                if (needle in buf) if isinstance(needle, bytes) else needle.search(buf):
                    return buf
        raise TimeoutError(f"timed out waiting for {needle!r}; last output: {buf[-300:]!r}")

    def run(self, cmd, timeout=60.0):
        self.ser.reset_input_buffer()
        self.ser.write(cmd.encode() + b"\r\n")
        out = self.until(PROMPT, timeout).decode("utf-8", "replace")
        lines = [l for l in out.replace("\r", "").split("\n") if l.strip() not in ("", "#", cmd.strip())]
        return "\n".join(lines)

    def put(self, data, remote):
        self.ser.reset_input_buffer()
        self.ser.write(f"tangput {len(data)} {remote}\r\n".encode())
        out = self.until(re.compile(rb"tangput: (ready for|bad|cannot|not enough|run it)[^\n]*\n"), 15.0)
        if b"ready for" not in out:
            raise RuntimeError(out.decode("utf-8", "replace").strip())
        self.ser.write(data)
        self.ser.flush()
        out = self.until(re.compile(rb"tangput: (wrote|write failed)[^\n]*\n"), max(60.0, len(data) / 20000))
        if b"tangput: wrote" not in out:
            raise RuntimeError(out.decode("utf-8", "replace").strip())

    def get(self, remote):
        self.ser.reset_input_buffer()
        self.ser.write(f"tangget {remote}\r\n".encode())
        head = self.until(re.compile(rb"tangget: (\d+) bytes at \d+ of \d+\r\n|tangget: (bad|cannot)[^\n]*\n"), 15.0)
        m = re.search(rb"tangget: (\d+) bytes at \d+ of \d+\r\n", head)
        if not m:
            raise RuntimeError(head.decode("utf-8", "replace").strip())
        want = int(m.group(1))
        data = head[m.end():]
        end = time.time() + max(60.0, want / 20000)
        while len(data) < want and time.time() < end:
            data += self.ser.read(min(65536, want - len(data)))
        if len(data) < want:
            raise RuntimeError(f"tangget: short read, {len(data)} of {want} bytes")
        try:
            self.until(PROMPT, 5.0)
        except TimeoutError:
            pass
        return data[:want]

    def probe(self):
        out = self.run("fpga", 10.0)
        m = re.search(r"fpga: core (\d+) answering on UART1 at (\d+) baud", out)
        return (int(m.group(1)), int(m.group(2))) if m else None, out


def put_verified(con, path, remote, verify=True):
    data = open(path, "rb").read()
    digest = hashlib.sha256(data).hexdigest()
    t0 = time.time()
    con.put(data, remote)
    print(f"put {len(data)} bytes -> {remote} in {time.time() - t0:.1f}s  sha256 {digest[:16]}")
    if verify:
        back = con.get(remote)
        if hashlib.sha256(back).hexdigest() != digest:
            raise RuntimeError(f"readback of {remote} differs from {path}: the card copy is corrupt")
        print("verified by readback")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", help="console device (default: autodetect ffff:5454)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("load", help="deploy a .bin and start it")
    p.add_argument("bin")
    p.add_argument("--name", help=f"file name under {CORE_DIR} (default: the local name)")
    p.add_argument("--no-verify", action="store_true")
    p.add_argument("--expect-id", type=lambda s: int(s, 0), help="fail unless this core ID answers")
    sub.add_parser("probe", help="ask which core answers the link")
    p = sub.add_parser("put")
    p.add_argument("local")
    p.add_argument("remote")
    p.add_argument("--no-verify", action="store_true")
    p = sub.add_parser("get")
    p.add_argument("remote")
    p.add_argument("local")
    p = sub.add_parser("run")
    p.add_argument("command", nargs=argparse.REMAINDER)
    p = sub.add_parser("query", help="send a raw frame through fpgapipe, print the reply")
    p.add_argument("frame", help="hex, e.g. aa000101")
    p.add_argument("--expect", type=int, default=5, help="reply bytes to wait for")
    p.add_argument("--direct", action="store_true",
                   help="one-wire: talk to the core's UART on the FT2232 (/dev/ttyUSB1, 2 Mbaud), no fpgapipe")
    a = ap.parse_args()

    if a.cmd == "query" and a.direct:
        port = a.port or (sorted(glob.glob("/dev/serial/by-id/*USB_Debugger*if01*")) or ["/dev/ttyUSB1"])[0]
        with serial.Serial(port, 2000000, timeout=0.1) as s:
            # The FT2232 keeps bytes the core sent before the port was opened;
            # reset_input_buffer() does not reach them, so drain until quiet.
            end = time.time() + 3.0
            while s.read(4096) and time.time() < end:
                pass
            s.write(bytes.fromhex(a.frame))
            buf, end = b"", time.time() + 1.0
            while len(buf) < a.expect and time.time() < end:
                buf += s.read(a.expect - len(buf))
        print(buf.hex(" ") or "(no reply)")
        return 0 if buf[:1] == b"\xaa" else 1

    port = a.port or find_port()
    if not port or not os.path.exists(port):
        print("no TinyTang console found (ffff:5454).  Is TinyTang running?  A board in "
              "one-wire mode (FT2232, 0403:6010) has no console: use load_onewire.sh.", file=sys.stderr)
        return 2
    con = Console(port)
    try:
        if a.cmd == "load":
            if a.bin.endswith(".fs"):
                print("tangload takes the .bin (build.sh writes one beside the .fs)", file=sys.stderr)
                return 1
            if ".UNTIMED." in os.path.basename(a.bin):
                print("refusing an UNTIMED image: it did not pass timing (see tinytang-timing)", file=sys.stderr)
                return 1
            remote = f"{CORE_DIR}/{a.name or os.path.basename(a.bin)}"
            if not remote.endswith(".bin"):
                remote += ".bin"
            put_verified(con, a.bin, remote, not a.no_verify)
            out = con.run(f"tangload {remote}", 120.0)
            print(out)
            if "tangload: core loaded" not in out:
                return 1
            time.sleep(0.5)
            ident, out = con.probe()
            print(out)
            if ident is None:
                print("loaded, but no core answers the link: it will run, without TinyTang's "
                      "overlay, input or ROM loading (see tinytang-hdl)")
                return 0 if a.expect_id is None else 1
            if a.expect_id is not None and ident[0] != a.expect_id:
                print(f"expected core id {a.expect_id}, got {ident[0]}")
                return 1
            return 0
        if a.cmd == "probe":
            ident, out = con.probe()
            print(out)
            return 0 if ident else 1
        if a.cmd == "put":
            put_verified(con, a.local, a.remote, not a.no_verify)
            return 0
        if a.cmd == "get":
            data = con.get(a.remote)
            open(a.local, "wb").write(data)
            print(f"got {len(data)} bytes  sha256 {hashlib.sha256(data).hexdigest()[:16]}")
            return 0
        if a.cmd == "run":
            print(con.run(" ".join(a.command), 120.0))
            return 0
        if a.cmd == "query":
            # fpgapipe hands the console to the FPGA link, unframed, until the
            # port closes: from here on every byte goes to and from the core.
            con.ser.write(b"fpgapipe\r\n")
            con.until(b"close the port to end", 5.0)
            time.sleep(0.2)
            con.ser.reset_input_buffer()
            con.ser.write(bytes.fromhex(a.frame))
            buf, end = b"", time.time() + 1.5
            while len(buf) < a.expect and time.time() < end:
                buf += con.ser.read(a.expect - len(buf))
            print(buf.hex(" ") or "(no reply)")
            return 0 if buf[:1] == b"\xaa" else 1
    except (RuntimeError, TimeoutError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
