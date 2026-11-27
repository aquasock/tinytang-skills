#!/usr/bin/env bash
# Synthesize once, then place and route over several seeds in parallel.
#
#   sweep.sh -o <base> [-s 1-12] [-j N] -- <build.sh arguments without -o/-S>
#
#   sweep.sh -o build/sweep -s 1-8 -j 4 -- -t top -c top.cst -s top.sdc src/*.v
#
# Layout: <base>/synth/ (netlist, synth gates), <base>/s<N>/ (one build each,
# with its own nextpnr.log and, if it closed, <top>.fs/.bin).  Finish with
#   census.py <base>
#
# Memory: one nextpnr on a 60%-full GW5AST-138C takes ~0.8 GB; the default -j
# is min(nproc, free GB) so a sweep never pushes the machine into swap.
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
build="${TT_BUILD:-$here/../../tinytang-build/scripts/build.sh}"
[[ -f "$build" ]] || { echo "build.sh not found at $build (set TT_BUILD)" >&2; exit 2; }

base="" seeds="1-12" jobs=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) base=$2; shift 2 ;;
        -s) seeds=$2; shift 2 ;;
        -j) jobs=$2; shift 2 ;;
        --) shift; break ;;
        *) echo "usage: sweep.sh -o base [-s 1-12] [-j N] -- build args" >&2; exit 2 ;;
    esac
done
[[ -n "$base" && $# -gt 0 ]] || { echo "usage: sweep.sh -o base [-s 1-12] [-j N] -- build args" >&2; exit 2; }
args=("$@")
top=""; for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[i]}" == -t ]] && top=${args[i+1]}; done
[[ -n "$top" ]] || { echo "build args need -t <top>" >&2; exit 2; }

list=()
IFS=, read -ra parts <<<"$seeds"
for p in "${parts[@]}"; do
    if [[ "$p" == *-* ]]; then for ((n = ${p%-*}; n <= ${p#*-}; n++)); do list+=("$n"); done
    else list+=("$p"); fi
done
if [[ -z "$jobs" ]]; then
    free_gb=$(awk '/MemAvailable/ {print int($2 / 1048576)}' /proc/meminfo)
    jobs=$(( free_gb < $(nproc) ? free_gb : $(nproc) )); (( jobs >= 1 )) || jobs=1
fi
mkdir -p "$base"
echo "sweep: ${#list[@]} seed(s), $jobs at a time, into $base"

bash "$build" -o "$base/synth" --synth-only "${args[@]}"
netlist="$base/synth/$top.json"

# nextpnr exits 0 on timing failure (build.sh passes --timing-allow-fail), so a
# non-zero status here is a gate verdict, not a crash; census.py reads the logs.
printf '%s\n' "${list[@]}" | xargs -P "$jobs" -I{} bash -c '
    bash "$0" --netlist "'"$netlist"'" -o "'"$base"'/s{}" -S {} "${@}" >"'"$base"'/s{}.out" 2>&1
    echo "seed {}: $(tail -1 "'"$base"'/s{}.out")"
' "$build" "${args[@]}" || true

"${TT_PY:-python3}" "$here/census.py" "$base"
