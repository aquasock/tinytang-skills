#!/usr/bin/env python3
"""Refuse a synthesized netlist that puts fabric logic in a clock path.

    clock_check.py <synth.json> [--allow NET ...]

On GW5A, yosys keeps only a plain falling-edge flop (no enable, no reset) as a
true DFFN.  A falling-edge flop with an enable or reset becomes a rising-edge
DFF*E clocked by a LUT1 inverter of the clock.  That inverted clock reaches its
flops on general routing, nanoseconds late, and nextpnr does not time paths
between it and the real clock.  Gated or muxed clocks have the same problem.
Designs built this way pass simulation and fail on the board.

The check: no LUT/MUX output may drive a clock pin (flop CLK, block RAM
CLKA/CLKB, LUT RAM CLK, serializer PCLK/FCLK, CLKDIV HCLKIN, ...).
It also reports the DFFN count so a change is visible.
Exit 0 = clean, 1 = fabric logic drives a clock, 2 = usage/parse error.
"""
import argparse
import json
import sys

CLOCK_PINS = {"CLK", "CLKA", "CLKB", "PCLK", "FCLK", "HCLKIN", "CLKIN", "ICLK", "OCLK"}
LOGIC = ("LUT1", "LUT2", "LUT3", "LUT4", "LUT5", "LUT6", "MUX2", "MUX2_LUT5",
         "MUX2_LUT6", "MUX2_LUT7", "MUX2_LUT8", "ALU")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("json")
    ap.add_argument("--allow", nargs="*", default=[], help="net names to accept")
    a = ap.parse_args()
    try:
        mods = json.load(open(a.json))["modules"]
    except (OSError, ValueError, KeyError) as e:
        print(f"clock_check: {e}", file=sys.stderr)
        return 2
    top = [m for m in mods.values() if m.get("attributes", {}).get("top")]
    if len(top) != 1:
        print("clock_check: expected one flattened top module", file=sys.stderr)
        return 2
    m = top[0]
    names = {}
    for net, info in m.get("netnames", {}).items():
        for b in info["bits"]:
            if isinstance(b, int):
                if b not in names or info.get("hide_name", 0) == 0:
                    names[b] = net

    driven_by_logic = {}
    clock_sinks = {}
    dffn = 0
    for cname, c in m["cells"].items():
        t = c["type"]
        if t.startswith("DFFN"):
            dffn += 1
        dirs = c.get("port_directions", {})
        for port, bits in c["connections"].items():
            for b in bits:
                if not isinstance(b, int):
                    continue
                if t in LOGIC and dirs.get(port) == "output":
                    driven_by_logic[b] = (cname, t)
                if port in CLOCK_PINS and dirs.get(port, "input") == "input":
                    clock_sinks.setdefault(b, []).append((cname, t))

    bad = []
    for b, sinks in clock_sinks.items():
        if b in driven_by_logic and names.get(b) not in a.allow:
            bad.append((names.get(b, f"bit {b}"), driven_by_logic[b], sinks))

    print(f"clock_check: {dffn} DFFN-type flops")
    for net, (drv, dtype), sinks in bad:
        print(f"  FAIL  clock net '{net}' is driven by {dtype} '{drv}' and clocks "
              f"{len(sinks)} cell(s), e.g. {sinks[0][1]} '{sinks[0][0]}'")
    if bad:
        print("clock_check: FAIL (fabric logic in a clock path; see tinytang-hdl pitfalls)")
        return 1
    print("clock_check: no LUT drives a clock")
    return 0


if __name__ == "__main__":
    sys.exit(main())
