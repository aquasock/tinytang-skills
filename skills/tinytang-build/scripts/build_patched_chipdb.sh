#!/usr/bin/env bash
# Build a nextpnr-himbaechel whose GW5AST-138C chipdb carries the timing arcs
# the fork's generator leaves out (nextpnr_arcs.patch, beside this script):
#
#   * LUT1, LUT2 and LUT3 get the LUT4's arcs.  Without them every path through
#     one of those cells is timed for neither setup nor hold, silently, and the
#     reported Fmax is far too optimistic (a real design went from "100 MHz,
#     PASS" to 53-60 MHz once timed).
#   * LUT RAM (RAM16SDP4) data inputs get their setup/hold check; the generator
#     spelled the port "DI[n" without the closing bracket.
#
#   scripts/build_patched_chipdb.sh <out-dir>
#
# Needs: NEXTPNR_SRC   the fork's source checkout (epic/gw5ast138c)
#        NEXTPNR_BUILD the fork's cmake build dir (holds nextpnr-himbaechel and bba/bbasm)
#        APICULA_FORK  the fork's apicula with apycula/GW5AST-138C.msgpack.xz
#
# The fork's tree is not modified.  First the UNPATCHED generator is run and
# must reproduce the installed chipdb byte for byte (proving the inputs match),
# then the patched one is written to <out-dir>/share/himbaechel/gowin/ and the
# binary copied beside it.  Use it with NEXTPNR_HIMBAECHEL=<out-dir>/nextpnr-himbaechel.
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
out="$(realpath -m "${1:?usage: build_patched_chipdb.sh <out-dir>}")"
fork="${NEXTPNR_SRC:?set NEXTPNR_SRC to the nextpnr fork checkout}"
build="${NEXTPNR_BUILD:?set NEXTPNR_BUILD to the fork build dir}"
apicula="${APICULA_FORK:?set APICULA_FORK}"
[[ -n ${OSS_CAD_SUITE:-} ]] || {
    echo "set OSS_CAD_SUITE, or source scripts/env.sh first" >&2; exit 2; }
py="${PYTHON3:-$OSS_CAD_SUITE/py3bin/python3}"
src="$fork/himbaechel/uarch/gowin"
installed="$build/share/himbaechel/gowin/chipdb-GW5AST-138C.bin"
[[ -f "$installed" ]] || { echo "no installed chipdb at $installed" >&2; exit 2; }
[[ -x "$build/bba/bbasm" ]] || { echo "no bbasm at $build/bba/bbasm" >&2; exit 2; }

mirror() {      # link every generator file except gowin_arch_gen.py
    mkdir -p "$1/himbaechel/uarch/gowin"
    ln -sfn "$fork/himbaechel/himbaechel_dbgen" "$1/himbaechel/himbaechel_dbgen"
    for f in "$src"/*; do
        case "$(basename "$f")" in
            gowin_arch_gen.py|__pycache__) ;;
            *) ln -sfn "$f" "$1/himbaechel/uarch/gowin/$(basename "$f")" ;;
        esac
    done
    cp "$src/gowin_arch_gen.py" "$1/himbaechel/uarch/gowin/gowin_arch_gen.py"
}
generate() {    # dir out.bin
    (cd "$1/himbaechel/uarch/gowin" &&
        PYTHONPATH="$apicula" "$py" gowin_arch_gen.py -d GW5AST-138C -o "$1/chipdb.bba" >"$1/gen.log" 2>&1) \
        || { tail -20 "$1/gen.log" >&2; exit 1; }
    "$build/bba/bbasm" --le "$1/chipdb.bba" "$2"
}

mkdir -p "$out/share/himbaechel/gowin"
echo "control: the unpatched generator must reproduce the installed chipdb"
mirror "$out/gen"
generate "$out/gen" "$out/gen/control.bin"
cmp "$out/gen/control.bin" "$installed" || {
    echo "control differs: database, generator and build are not one revision" >&2; exit 1; }
echo "  identical"

echo "patched"
mirror "$out/genfix"
(cd "$out/genfix" && patch -p1 --quiet <"$here/nextpnr_arcs.patch")
generate "$out/genfix" "$out/share/himbaechel/gowin/chipdb-GW5AST-138C.bin"
cp "$build/nextpnr-himbaechel" "$out/nextpnr-himbaechel"
rm -f "$out"/gen*/chipdb.bba
sha256sum "$out/share/himbaechel/gowin/chipdb-GW5AST-138C.bin" "$out/nextpnr-himbaechel"
echo "export NEXTPNR_HIMBAECHEL=$out/nextpnr-himbaechel"
