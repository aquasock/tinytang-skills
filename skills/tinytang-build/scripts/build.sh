#!/usr/bin/env bash
# Build a Tang Console 138K bitstream with the open flow, refusing anything that
# would ship a broken image.
#
#   build.sh -t <top> -c <pins.cst> -s <clocks.sdc> -o <out-dir> [options] [--] <sources...>
#
#   -S <n>              placement seed (default 1)
#   -D <NAME[=val]>     preprocessor define (repeatable)
#   -I <dir>            include directory (repeatable)
#   --allow-undriven    do not fail on "used but has no driver" wires
#   --slang             read SystemVerilog with the slang front end (packages,
#                       interfaces, structs); Gowin primitives handled for you
#   --setundef          give undriven wires and uninitialised flops value 0
#                       (for RTL that relies on the vendor flow's power-up zeros)
#   --allow-hold        do not fail on hold violations (diagnostic only)
#   --synth-only        stop after synthesis and its gates
#   --netlist <json>    skip synthesis and place this netlist (from a --synth-only
#                       run; its gates already passed).  Used by seed sweeps.
#   --pack-anyway       pack even when timing fails; output is <top>.UNTIMED.fs
#                       and must never be deployed
#
#   TT_SYNTH_EXTRA      extra synth_gowin arguments (e.g. "-nowidelut")
#   TT_NEXTPNR_EXTRA    extra nextpnr arguments (e.g. "--placer-heap-beta 0.7")
#   TT_YOSYS_READ       replace the default read step entirely (e.g. a read_slang
#                       command); sources given on the command line are then ignored
#
# Outputs in <out-dir>: <top>.json (netlist), pnr.json, nextpnr.log, <top>.fs,
# <top>.bin (for tangload), SHA256SUMS, build-info.txt.
# Exit: 0 shipped, 1 a gate failed, 2 usage or toolchain problem.
set -euo pipefail
export LC_ALL=C
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

top="" cst="" sdc="" out="" seed=1 allow_undriven=0 allow_hold=0 pack_anyway=0 slang=0 setundef=0 synth_only=0 netlist=""
defs=() incs=() srcs=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -t) top=$2; shift 2 ;;
        -c) cst=$2; shift 2 ;;
        -s) sdc=$2; shift 2 ;;
        -o) out=$2; shift 2 ;;
        -S) seed=$2; shift 2 ;;
        -D) defs+=("-D$2"); shift 2 ;;
        -I) incs+=("-I$(realpath "$2")"); shift 2 ;;
        --allow-undriven) allow_undriven=1; shift ;;
        --slang) slang=1; shift ;;
        --setundef) setundef=1; shift ;;
        --allow-hold) allow_hold=1; shift ;;
        --synth-only) synth_only=1; shift ;;
        --netlist) netlist=$2; shift 2 ;;
        --pack-anyway) pack_anyway=1; shift ;;
        -h|--help) awk 'NR>1 && !/^#/{exit} NR>1{sub(/^# ?/,""); print}' "${BASH_SOURCE[0]}"; exit 0 ;;
        --) shift; srcs+=("$@"); break ;;
        -*) echo "unknown option $1" >&2; exit 2 ;;
        *) srcs+=("$1"); shift ;;
    esac
done
[[ -n "$top" && -n "$cst" && -n "$sdc" && -n "$out" ]] || { echo "need -t -c -s -o (see --help)" >&2; exit 2; }
[[ ${#srcs[@]} -gt 0 || -n "${TT_YOSYS_READ:-}" || -n "$netlist" ]] || { echo "no sources" >&2; exit 2; }
[[ -z "$netlist" || -f "$netlist" ]] || { echo "missing: $netlist" >&2; exit 2; }
for f in "$cst" "$sdc" "${srcs[@]}"; do [[ -f "$f" ]] || { echo "missing: $f" >&2; exit 2; }; done

# shellcheck disable=SC1091
source "$here/env.sh"
[[ -x "$NEXTPNR_HIMBAECHEL" ]] || { echo "no nextpnr fork at $NEXTPNR_HIMBAECHEL; run check_toolchain.sh" >&2; exit 2; }
mkdir -p "$out"
out="$(cd "$out" && pwd)"
cst="$(realpath "$cst")"; sdc="$(realpath "$sdc")"
abs=(); for f in "${srcs[@]}"; do abs+=("$(realpath "$f")"); done
die() { echo "BUILD FAILED: $*" >&2; exit 1; }

# ------------------------------------------------------------------ synthesis
if [[ -n "$netlist" ]]; then
    [[ "$(realpath "$netlist")" == "$out/$top.json" ]] || cp "$netlist" "$out/$top.json"
    echo "=== synth skipped (netlist $netlist)"
else
echo "=== synth ($top)"
if [[ -n "${TT_YOSYS_READ:-}" ]]; then
    read_cmd="$TT_YOSYS_READ"
elif [[ $slang -eq 1 ]]; then
    # slang must see every Gowin primitive's declaration (for its parameters) and
    # each one the design instantiates must also be blackboxed, or the instance
    # is dropped without a word.  The library copies need two edits first:
    # specify blocks removed (slang rejects them) and cells_xtra's body-less
    # LUT5 removed (it collides with cells_sim's).
    shim="$out/shim"; mkdir -p "$shim"
    lib="$(yosys-config --datdir)/gowin"
    strip() {   # in out [module...]
        local in=$1 o=$2; shift 2
        awk -v names="$(printf '%s\n' "$@" | paste -sd'|')" '
            /^[[:space:]]*specify[[:space:]]*$/ {sp=1; next}
            sp && /^[[:space:]]*endspecify/ {sp=0; next}
            sp {next}
            names != "" && $0 ~ "^module (" names ")[ (]" {m=1; next}
            m && /^endmodule/ {m=0; next}
            m {next}
            {print}' "$in" > "$o"
    }
    strip "$lib/cells_sim.v" "$shim/cells_sim.v"
    strip "$lib/cells_xtra_gw5a.v" "$shim/cells_xtra.v" LUT5
    bb=()
    for m in $(grep -hoE '^[[:space:]]*module [A-Za-z_][A-Za-z0-9_]*' "$shim"/cells_*.v | awk '{print $2}' | sort -u); do
        grep -qE "^[[:space:]]*$m([[:space:]]|#|\(|$)" "${abs[@]}" && bb+=(--blackboxed-module "$m")
    done
    echo "slang: blackboxing $((${#bb[@]} / 2)) primitive(s): $(printf '%s ' "${bb[@]}" | sed 's/--blackboxed-module //g')"
    read_cmd="read_verilog -lib $shim/cells_xtra.v
    read_slang --std 1800-2017 --single-unit -U SYNTHESIS ${defs[*]} ${incs[*]} --allow-use-before-declare \
        --allow-lib-module-redef ${bb[*]} -v $shim/cells_sim.v -v $shim/cells_xtra.v ${abs[*]}"
else
    read_cmd="read_verilog -sv ${defs[*]} ${incs[*]} ${abs[*]}"
fi
undef=""; [[ $setundef -eq 1 ]] && undef="setundef -undriven -zero; setundef -zero -init"
yosys -q -l "$out/synth.log" -p "
    $read_cmd
    $undef
    synth_gowin -family gw5a -top $top ${TT_SYNTH_EXTRA:-} -json $out/$top.json
" >/dev/null 2>"$out/synth.err" || { grep -m5 ERROR "$out/synth.log" >&2; die "yosys failed (see $out/synth.log)"; }

# Yosys resolves these silently in the netlist; the log is the only trace.
n=$(grep -c "multiple conflicting drivers" "$out/synth.log" || true)
[[ $n -eq 0 ]] || { grep "multiple conflicting drivers" "$out/synth.log" | sort -u | head >&2
    die "$n conflicting-driver warning(s): a signal is driven from two processes (static function? two always blocks?)"; }
n=$(grep -c "is used but has no driver" "$out/synth.log" || true)
if [[ $n -ne 0 ]]; then
    grep "is used but has no driver" "$out/synth.log" | sort -u | head >&2
    [[ $allow_undriven -eq 1 ]] || die "$n undriven wire(s): yosys treats them as x and may delete logic built on them"
fi
grep -q "found logic loop" "$out/synth.log" && die "combinational loop (see $out/synth.log)"
"$TT_PY" "$here/clock_check.py" "$out/$top.json" | tee "$out/clock-check.log" || die "clock check"
grep -E "^\s+[0-9]+\s+(DFF|LUT|RAM16|SDPB|DPB|SP|ALU|MUX2)" "$out/synth.log" | tail -30 > "$out/cells.txt" || true
fi
[[ $synth_only -eq 1 ]] && { echo "SYNTH OK: $out/$top.json"; exit 0; }

# ------------------------------------------------------------ place and route
# oss-cad-suite ships a stock apicula; a wrong APICULA_FORK silently falls back to it.
got=$("$TT_PY" -c 'import apycula, os; print(os.path.realpath(os.path.dirname(apycula.__file__)))' 2>/dev/null || true)
[[ "$got" == "$(realpath -m "$APICULA_FORK/apycula")" ]] || \
    die "apycula resolves to '${got:-nothing}', not the fork at $APICULA_FORK (set APICULA_FORK)"
echo "=== pnr (seed $seed)"
# Clocks on get_ports would stop at the IBUF; move them to its output (sdc_ports.py).
"$TT_PY" "$here/sdc_ports.py" "$out/$top.json" "$sdc" "$out/clocks.sdc" || die "sdc_ports"
# --timing-allow-fail so nextpnr always writes its report; timing_check.py judges.
# shellcheck disable=SC2086
"$NEXTPNR_HIMBAECHEL" --json "$out/$top.json" --write "$out/pnr.json" \
    --device "$TT_DEVICE" --vopt cst="$cst" --sdc "$out/clocks.sdc" --seed "$seed" \
    --timing-allow-fail --report "$out/report.json" ${TT_NEXTPNR_EXTRA:-} \
    >"$out/nextpnr.log" 2>&1 || { tail -25 "$out/nextpnr.log" >&2; die "nextpnr failed (see $out/nextpnr.log)"; }

# A constraint naming nothing is only Info/Warning in nextpnr.  It must not be.
#   CST:  "Info: Cell <name> not found"           (IO_LOC, INS_LOC, IO_PORT ...)
#   SDC:  "Warning: cell pin '<pin>' not found"   (get_pins)
#         "Warning: get_nets argument 'x' matched no objects."
#         get_ports with a bad name prints nothing; timing_check.py --sdc catches it.
if grep -nE "^(Info|Warning): (Cell .* not found|(cell pin|net|port|cell) '.*' not found|.*matched no objects)" \
        "$out/nextpnr.log" >"$out/unmatched.txt"; then
    cat "$out/unmatched.txt" >&2
    die "a constraint matched nothing (names must match the flattened netlist)"
fi

echo "=== timing"
gate=0
hold=(); [[ $allow_hold -eq 1 ]] && hold=(--allow-hold)
"$TT_PY" "$here/timing_check.py" "$out/nextpnr.log" --sdc "$sdc" "${hold[@]}" | tee "$out/timing.txt" || gate=$?
if [[ $gate -ne 0 && $pack_anyway -ne 1 ]]; then
    die "timing not closed: try other seeds (tinytang-timing) or fix the critical path"
fi
name="$top"; [[ $gate -ne 0 ]] && name="$top.UNTIMED"

# ------------------------------------------------------------------- pack
echo "=== pack"
"$TT_PY" -m apycula.gowin_pack -d "$TT_FAMILY" -o "$out/$name.fs" "$out/pnr.json" \
    >"$out/pack.log" 2>&1 || { tail -20 "$out/pack.log" >&2
    die "gowin_pack failed (a bare KeyError means nextpnr's chipdb and apicula's database are different revisions)"; }
"$TT_PY" "$here/fs2bin.py" "$out/$name.fs" "$out/$name.bin" >/dev/null
(cd "$out" && sha256sum "$name.fs" "$name.bin" > SHA256SUMS)
{
    echo "top $top"; echo "seed $seed"; echo "date $(date -Is)"
    echo "nextpnr $NEXTPNR_HIMBAECHEL"
    echo "chipdb $(sha256sum "$(dirname "$NEXTPNR_HIMBAECHEL")/share/himbaechel/gowin/chipdb-GW5AST-138C.bin" | cut -c1-16)"
    echo "apicula $(git -C "$APICULA_FORK" rev-parse --short HEAD 2>/dev/null || echo '?')"
    echo "synth_extra ${TT_SYNTH_EXTRA:-}"; echo "nextpnr_extra ${TT_NEXTPNR_EXTRA:-}"
    cat "$out/timing.txt"
} > "$out/build-info.txt"
cat "$out/SHA256SUMS"
[[ $gate -eq 0 ]] && echo "BUILD OK: $out/$name.bin" || { echo "UNTIMED image (do not deploy): $out/$name.fs"; exit 1; }
