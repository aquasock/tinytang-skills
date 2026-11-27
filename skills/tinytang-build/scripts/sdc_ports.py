#!/usr/bin/env python3
"""Move SDC clocks declared on top-level ports onto the input buffer's output.

    sdc_ports.py <netlist.json> <in.sdc> <out.sdc>

nextpnr's Gowin backend applies `create_clock ... [get_ports {sys_clk}]` to the
pad-side net, in front of the IBUF yosys inserted, and never carries it through
the buffer.  Logic clocked straight from the pin then sits on the IBUF's output
net, unconstrained, and is timed at the 12 MHz default.  This rewrites each
such `get_ports {X}` to `get_pins {<IBUF of X>/O}`, which is the net the flops
(or a PLL's CLKIN) actually see.  Ports without an IBUF, or names that match no
port, are left alone; timing_check.py --sdc reports those.
"""
import json
import re
import sys

PORTS = re.compile(r"\[get_ports\s+(?:\{\s*([^}\s]+)\s*\}|([^\]\s]+))\s*\]")


def ibuf_of_port(netlist, top=None):
    mods = netlist["modules"]
    if top is None:
        top = next(n for n, m in mods.items() if m.get("attributes", {}).get("top"))
    mod = mods[top]
    bit_port = {}
    for name, p in mod["ports"].items():
        if p["direction"] == "input" and len(p["bits"]) == 1:
            bit_port[p["bits"][0]] = name
    out = {}
    for cname, c in mod["cells"].items():
        if c["type"] == "IBUF":
            bits = c["connections"].get("I", [])
            if len(bits) == 1 and bits[0] in bit_port:
                out[bit_port[bits[0]]] = cname
    return out


def main():
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    netlist, src, dst = sys.argv[1:]
    buf = ibuf_of_port(json.load(open(netlist)))

    def sub(m):
        port = m.group(1) or m.group(2)
        if port in buf:
            print(f"sdc: clock on port {port} -> pin {buf[port]}/O")
            return "[get_pins {%s/O}]" % buf[port]
        return m.group(0)

    with open(dst, "w") as f:
        for line in open(src):
            f.write(PORTS.sub(sub, line) if "create_clock" in line else line)
    return 0


if __name__ == "__main__":
    sys.exit(main())
