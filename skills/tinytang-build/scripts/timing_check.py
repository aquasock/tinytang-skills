#!/usr/bin/env python3
"""Judge a nextpnr-himbaechel log: every clock meets its target, no hold
violation, and every clock the SDC declares was actually timed at its rate.

    timing_check.py <nextpnr.log> [--sdc clocks.sdc] [--allow-hold]

Only the post-route report counts: nextpnr prints a "Max frequency" block after
placement too, and that one is an estimate.  Exit 0 = pass, 1 = fail, 2 = the
log is unusable (routing never finished, file missing).
"""
import argparse
import re
import sys

FREQ = re.compile(r"Max frequency for clock\s+'([^']+)':\s+([0-9.]+) MHz \((PASS|FAIL) at ([0-9.]+) MHz\)")
HOLD = re.compile(r"(\d+) Hold/min time violations")
PERIOD = re.compile(r"create_clock\b.*?-period\s+([0-9.]+)")
APPLIED = re.compile(r"constraining clock net '([^']+)' to ([0-9.]+) MHz")


def parse(text):
    """Return (clocks, hold_count, routed). clocks: name -> (fmax, target, ok)."""
    mark = text.rfind("Routing complete")
    if mark < 0:
        return {}, 0, False
    tail = text[mark:]
    clocks = {}
    for name, fmax, verdict, target in FREQ.findall(tail):
        clocks[name] = (float(fmax), float(target), verdict == "PASS")
    hold = sum(int(n) for n in HOLD.findall(tail))
    if hold == 0:
        hold = tail.count("Hold/min time violation for clock")
    return clocks, hold, True


def sdc_targets(path):
    targets = []
    for line in open(path):
        line = line.split("#", 1)[0]
        m = PERIOD.search(line)
        if m:
            targets.append(1000.0 / float(m.group(1)))
    return targets


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("log")
    ap.add_argument("--sdc", help="check every create_clock was timed at its rate")
    ap.add_argument("--allow-hold", action="store_true",
                    help="report hold violations but do not fail on them")
    a = ap.parse_args()
    try:
        text = open(a.log, errors="replace").read()
    except OSError as e:
        print(f"timing: {e}", file=sys.stderr)
        return 2
    clocks, hold, routed = parse(text)
    if not routed:
        print("timing: no post-route report (routing failed or log truncated)")
        return 2
    bad = False
    for name, (fmax, target, ok) in sorted(clocks.items()):
        slack_ns = 1000.0 / target - 1000.0 / fmax if fmax > 0 else float("-inf")
        print(f"  {'PASS' if ok else 'FAIL'}  {name:<24} {fmax:9.2f} MHz  target {target:8.2f}  slack {slack_ns:+.3f} ns")
        bad |= not ok
        if abs(target - 12.0) < 0.005:
            # nextpnr's default target: this domain has no constraint at all.
            print(f"  FAIL  {name} timed at nextpnr's 12 MHz default: it is unconstrained")
            bad = True
    print(f"  {'FAIL' if hold and not a.allow_hold else 'ok  '}  hold violations: {hold}")
    bad |= bool(hold) and not a.allow_hold
    if a.sdc:
        timed = [t for (_, t, _) in clocks.values()]
        applied = [(n, float(f)) for n, f in APPLIED.findall(text)]
        for want in sdc_targets(a.sdc):
            if any(abs(want - t) < 0.05 for t in timed):
                continue
            nets = [n for n, f in applied if abs(want - f) < 0.05]
            if nets:
                # Constrained, but nothing register-to-register on it: normal for a
                # serializer bit clock that only reaches OSER10/IDES FCLK pins.
                print(f"  note  {nets[0]:<24} {want:9.2f} MHz constrained, no register paths "
                      "(fine for a serializer FCLK; wrong if logic runs on it)")
            else:
                print(f"  FAIL  SDC clock {want:.2f} MHz was never applied to any net "
                      "(constraint matched nothing; constrain a primitive pin)")
                bad = True
    if not clocks:
        print("  FAIL  no clock was timed at all")
        bad = True
    print("timing: PASS" if not bad else "timing: FAIL")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
