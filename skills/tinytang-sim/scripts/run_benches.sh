#!/usr/bin/env bash
# Run a manifest of self-checking Icarus Verilog benches and compare each
# verdict with its expectation.
#
#   run_benches.sh <manifest> [-o build/sim] [-t seconds] [-k name-substring]
#
# Manifest: one bench per line, paths relative to the manifest's directory:
#
#   # name          expect  iverilog arguments
#   fifo            PASS    tb/tb_fifo.v rtl/fifo.v
#   fifo_mut_full   FAIL    -DMUTANT_FULL tb/tb_fifo.v rtl/fifo.v
#
# Gate-level rows simulate yosys' own synthesized netlist, which catches
# simulation/synthesis mismatches (x-optimisation, missing resets, latches):
#
#   %synth  fifo  fifo.v                       # writes @OUT@/fifo_syn.v
#   fifo_gate  PASS  -DGATE tb_fifo.v @OUT@/fifo_syn.v @CELLS_SIM@
#
# @OUT@ is the output directory, @CELLS_SIM@ yosys' Gowin simulation models.
# Flags after a "|" on a %synth row go to synth_gowin. yosys has no simulation
# models for block RAM (DPB, SDPB, DPX9B...), so a design with BSRAM needs
#   %synth  top  top.v | -nobram
#
# A bench must print exactly one line starting "RESULT: PASS" or
# "RESULT: FAIL".  No RESULT line (a hang, a $finish too early, a compile
# error) is always a failure, whatever was expected.  FAIL rows are mutants:
# a deliberate bug the bench has to catch; if a mutant passes, the bench is
# not testing what it claims to.
#
# Exit 0 when every row matched its expectation.
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$here/../../tinytang-build/scripts/env.sh" ]] && source "$here/../../tinytang-build/scripts/env.sh" >/dev/null 2>&1 || true

manifest="" out="build/sim" limit=120 only=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -t) limit=$2; shift 2 ;;
        -k) only=$2; shift 2 ;;
        -h|--help) awk 'NR>1 && !/^#/{exit} NR>1{sub(/^# ?/,""); print}' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) manifest=$1; shift ;;
    esac
done
[[ -f "$manifest" ]] || { echo "usage: run_benches.sh <manifest> [-o dir] [-t sec] [-k name]" >&2; exit 2; }
command -v iverilog >/dev/null || { echo "iverilog not found (oss-cad-suite)" >&2; exit 2; }
mdir="$(cd "$(dirname "$manifest")" && pwd)"
mkdir -p "$out"; out="$(cd "$out" && pwd)"

cells_sim="$(yosys-config --datdir 2>/dev/null)/gowin/cells_sim.v"
pass=0 bad=0
while read -r name expect args; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    args="${args%%#*}"
    if [[ "$name" == %synth ]]; then      # expect = top, args = sources [| synth flags]
        sflags=""
        if [[ "$args" == *"|"* ]]; then sflags="${args#*|}"; args="${args%%|*}"; fi
        # shellcheck disable=SC2086
        if (cd "$mdir" && yosys -q -l "$out/${expect}_syn.log" -p "read_verilog -sv $args;
                synth_gowin -family gw5a -noiopads $sflags -top $expect; write_verilog -noattr $out/${expect}_syn.v") >/dev/null 2>&1; then
            echo "  synth $expect -> $out/${expect}_syn.v"
        else
            echo "  BAD   %synth $expect failed (see $out/${expect}_syn.log)"; bad=$((bad + 1))
        fi
        continue
    fi
    args="${args//@OUT@/$out}"; args="${args//@CELLS_SIM@/$cells_sim}"
    [[ -n "$only" && "$name" != *"$only"* ]] && continue
    [[ "$expect" == PASS || "$expect" == FAIL ]] || { echo "  ????  $name: expect must be PASS or FAIL" >&2; bad=$((bad + 1)); continue; }
    log="$out/$name.log"
    # shellcheck disable=SC2086
    if ! (cd "$mdir" && iverilog -g2012 -Wall -Wno-timescale -o "$out/$name.vvp" $args) >"$log" 2>&1; then
        echo "  BAD   $name: does not compile (see $log)"; bad=$((bad + 1)); continue
    fi
    (cd "$mdir" && timeout "$limit" vvp -n "$out/$name.vvp") >>"$log" 2>&1 || true
    got=$(grep -m1 -oE "^RESULT: (PASS|FAIL)" "$log" | cut -d' ' -f2 || true)
    if [[ -z "$got" ]]; then
        echo "  BAD   $name: no RESULT line (hung past ${limit}s or ended early; see $log)"; bad=$((bad + 1))
    elif [[ "$got" == "$expect" ]]; then
        printf '  ok    %-28s %s%s\n' "$name" "$got" "$([[ $expect == FAIL ]] && echo ' (mutant caught)')"
        pass=$((pass + 1))
    elif [[ "$expect" == FAIL ]]; then
        echo "  BAD   $name: mutant PASSED, the bench does not detect this bug"; bad=$((bad + 1))
    else
        echo "  BAD   $name: FAIL"; grep -m5 -iE "error|mismatch|expected|fail" "$log" | sed 's/^/        /'; bad=$((bad + 1))
    fi
done <"$manifest"
echo "sim: $pass ok, $bad bad"
[[ $bad -eq 0 ]]
