#!/usr/bin/env python3
"""Condense nextpnr's post-route critical path report.

    critpath.py nextpnr.log [clock-substring]

For each clock (or the ones whose name contains the substring), and for each
cross-domain path, prints one line per hop:

    delay  cumulative  kind  cell-or-net  <- your source file:line

then a summary: logic levels, ns spent in logic vs routing, and which fix the
split points at.  Lines inside yosys' own techmap files are skipped when
naming the source, so the location shown is in your RTL.
"""
import re
import sys

HEAD = re.compile(r"Info: Critical path report for (?:clock '([^']+)'|cross-domain path '([^']+)' -> '([^']+)')")
STEP = re.compile(r"Info:\s+(clk-to-q|routing|logic|setup)\s+([0-9.\-]+)\s+([0-9.\-]+)\s+(Source|Net|Setup)\s+(\S+)")
SRC = re.compile(r"Info:\s+(\S+\.(?:s?v|vh|svh)):(\d+)")
LIBRARY = ("/share/yosys/", "cells_sim", "cells_map", "arith_map", "brams_map", "lutrams_map")


def reports(text):
    mark = text.rfind("Routing complete")
    text = text[mark:] if mark >= 0 else text
    cur = None
    for line in text.splitlines():
        m = HEAD.search(line)
        if m:
            if cur:
                yield cur
            title = m.group(1) or f"{m.group(2)} -> {m.group(3)}"
            cur = {"title": title, "cross": m.group(1) is None, "steps": []}
            continue
        if cur is None:
            continue
        if not line.startswith("Info:") or "Max frequency" in line or "Slack histogram" in line:
            yield cur
            cur = None
            continue
        m = STEP.search(line)
        if m:
            cur["steps"].append({"kind": m.group(1), "d": float(m.group(2)), "t": float(m.group(3)),
                                 "name": m.group(5), "src": None})
            continue
        m = SRC.search(line)
        if m and cur["steps"] and cur["steps"][-1]["src"] is None and not any(k in m.group(1) for k in LIBRARY):
            cur["steps"][-1]["src"] = f"{m.group(1).rsplit('/', 1)[-1]}:{m.group(2)}"
    if cur:
        yield cur


def main(argv):
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print(__doc__)
        return 2
    want = argv[2] if len(argv) > 2 else None
    text = open(argv[1], errors="replace").read()
    shown = 0
    for r in reports(text):
        if want and want not in r["title"]:
            continue
        if not r["steps"]:
            continue
        shown += 1
        print(f"== {'cross-domain ' if r['cross'] else ''}{r['title']}")
        for s in r["steps"]:
            where = f"  <- {s['src']}" if s["src"] else ""
            print(f"  {s['d']:6.2f} {s['t']:7.2f}  {s['kind']:<8} {s['name'][:70]}{where}")
        logic = sum(s["d"] for s in r["steps"] if s["kind"] in ("logic", "clk-to-q", "setup"))
        route = sum(s["d"] for s in r["steps"] if s["kind"] == "routing")
        levels = sum(1 for s in r["steps"] if s["kind"] == "logic")
        total = logic + route
        print(f"  total {total:.2f} ns: logic {logic:.2f} ({levels} levels), routing {route:.2f} "
              f"({100 * route / total if total else 0:.0f}%)")
        if r["cross"]:
            print("  hint: cross-domain.  Fine if the sink is a synchronizer's first flop or an async FIFO;"
                  " otherwise it is a CDC bug that no seed will fix.  Not a pass/fail verdict.")
        elif total and route / total > 0.6:
            print("  hint: routing-dominated.  The endpoints are far apart: register the signal near"
                  " its source, duplicate a high-fanout driver, or try other seeds.")
        elif levels > 4:
            print("  hint: logic-dominated.  Pipeline it (add a register stage), or precompute"
                  " part of the condition a cycle earlier.")
        print()
    if not shown:
        print("no matching critical path report (is the log routed?)")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
