#!/usr/bin/env python3
"""Timing census over seed-sweep directories.

    census.py <base> [<base> ...]

Reads <base>/s*/nextpnr.log (any directory holding a nextpnr.log works) and
prints, per seed, every clock's post-route Fmax against its target and the hold
violation count; then per clock the min / median / max Fmax across seeds; then
the seeds that close (every clock PASS and zero hold violations).

Only the post-route report counts: nextpnr prints a pre-route estimate first,
and it is routinely 10-30% optimistic.

Exit 0 if at least one seed closes, 1 if none, 2 if no routed log was found.
"""
import glob
import os
import re
import statistics
import sys

FREQ = re.compile(r"Max frequency for clock\s+'([^']+)':\s+([0-9.]+) MHz \((PASS|FAIL) at ([0-9.]+) MHz\)")
HOLD = re.compile(r"(\d+) Hold/min time violations")


def parse(path):
    text = open(path, errors="replace").read()
    mark = text.rfind("Routing complete")
    if mark < 0:
        state = "running" if "ERROR" not in text else "error"
        return None, state
    tail = text[mark:]
    clocks = {n: (float(f), float(t), v == "PASS") for n, f, v, t in FREQ.findall(tail)}
    hold = sum(int(n) for n in HOLD.findall(tail)) or tail.count("Hold/min time violation for clock")
    return (clocks, hold), "routed"


def seed_key(d):
    m = re.search(r"(\d+)$", os.path.basename(d))
    return (0, int(m.group(1))) if m else (1, d)


def main(argv):
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print(__doc__)
        return 2
    logs = []
    for base in argv[1:]:
        found = sorted(glob.glob(os.path.join(base, "*", "nextpnr.log")), key=lambda p: seed_key(os.path.dirname(p)))
        if os.path.isfile(os.path.join(base, "nextpnr.log")):
            found.insert(0, os.path.join(base, "nextpnr.log"))
        logs += found
    rows, pending = [], []
    for log in logs:
        res, state = parse(log)
        name = os.path.dirname(log)
        rel = os.path.relpath(name)
        name = rel if not rel.startswith("..") else name
        if res is None:
            pending.append((name, state))
        else:
            rows.append((name, *res))
    names = sorted({c for _, clocks, _ in rows for c in clocks})
    if not rows:
        for name, state in pending:
            print(f"  {name}: {state}")
        print("census: no routed log yet")
        return 2

    width = max(len(n) for n, _, _ in rows)
    print(f"{'seed':<{width}}  " + "  ".join(f"{c[:18]:>18}" for c in names) + "   hold  verdict")
    closing = []
    for name, clocks, hold in rows:
        cells, ok = [], hold == 0
        for c in names:
            if c in clocks:
                f, t, p = clocks[c]
                cells.append(f"{f:7.2f}/{t:<7.2f}{'  ' if p else ' x'}")
                ok &= p
            else:
                cells.append(f"{'-':>18}")
                ok = False
        print(f"{name:<{width}}  " + "  ".join(f"{s:>18}" for s in cells) + f"  {hold:5d}  {'CLOSES' if ok else 'fails'}")
        if ok:
            closing.append(name)
    for name, state in pending:
        print(f"{name:<{width}}  ({state})")

    print("\nper clock (MHz):   target     min  median     max  pass")
    for c in names:
        fs = [clocks[c][0] for _, clocks, _ in rows if c in clocks]
        target = next(clocks[c][1] for _, clocks, _ in rows if c in clocks)
        npass = sum(1 for _, clocks, _ in rows if c in clocks and clocks[c][2])
        print(f"  {c[:16]:<16} {target:7.2f} {min(fs):7.2f} {statistics.median(fs):7.2f} {max(fs):7.2f}  {npass}/{len(fs)}")

    if closing:
        best = max((r for r in rows if r[0] in closing),
                   key=lambda r: min(f / t for f, t, _ in r[1].values()))
        print(f"\nclosing: {len(closing)}/{len(rows)}: {' '.join(closing)}   best margin: {best[0]}")
        return 0
    print(f"\nclosing: 0/{len(rows)}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
