#!/usr/bin/env bash
# Check that the open GW5AST-138C toolchain is installed and consistent.
#
#   scripts/check_toolchain.sh
#
# Prints one line per check and exits non-zero if any required check fails.
# Uses the same variables as env.sh.
set -uo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$here/env.sh" || exit 2

fail=0
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fail=1; }
warn() { printf '  warn  %s\n' "$*"; }

command -v yosys >/dev/null && ok "yosys: $(yosys -V 2>/dev/null | head -1)" || bad "yosys not on PATH"
if yosys -q -p 'help read_slang' >/dev/null 2>&1; then ok "yosys read_slang available"
else warn "read_slang missing: only the built-in Verilog/SV reader is available"; fi

if [[ -x "$NEXTPNR_HIMBAECHEL" ]]; then
    ok "nextpnr: $NEXTPNR_HIMBAECHEL"
    db="$(dirname "$NEXTPNR_HIMBAECHEL")/share/himbaechel/gowin/chipdb-GW5AST-138C.bin"
    [[ -f "$db" ]] && ok "chipdb: $db ($(stat -c %s "$db") bytes)" \
                   || bad "no chipdb beside the binary: $db"
    if "$NEXTPNR_HIMBAECHEL" --version >/dev/null 2>&1; then ok "nextpnr runs (PYTHONHOME ok)"
    else bad "nextpnr does not start; is PYTHONHOME set after sourcing the suite?"; fi
    case "$NEXTPNR_HIMBAECHEL" in
        "$OSS_CAD_SUITE"/*) bad "nextpnr is the suite's own; it has no PLL or HCLK bels for this chip" ;;
    esac
else
    bad "nextpnr fork binary not found: $NEXTPNR_HIMBAECHEL (set NEXTPNR_HIMBAECHEL)"
fi

if [[ -d "$APICULA_FORK/apycula" ]]; then
    ok "apicula fork: $APICULA_FORK ($(git -C "$APICULA_FORK" rev-parse --short HEAD 2>/dev/null || echo '?'))"
    msg="$APICULA_FORK/apycula/GW5AST-138C.msgpack.xz"
    [[ -f "$msg" ]] && ok "device database: $msg ($(stat -c %s "$msg") bytes)" \
                    || bad "no device database $msg; regenerate it with chipdb_builder (see SKILL.md)"
    where=$("$TT_PY" -c 'import apycula, os; print(os.path.dirname(os.path.dirname(apycula.__file__)))' 2>/dev/null)
    [[ "$where" == "$(cd "$APICULA_FORK" && pwd)" ]] && ok "python imports the fork's apycula" \
        || bad "python imports apycula from '$where', not the fork"
else
    bad "apicula fork not found: $APICULA_FORK (set APICULA_FORK)"
fi

"$TT_PY" -c 'import msgspec' 2>/dev/null && ok "msgspec importable" \
    || bad "msgspec missing: pip install --target=$PYDEPS msgspec"

command -v openFPGALoader >/dev/null && ok "openFPGALoader: $(openFPGALoader --Version 2>&1 | head -1)" \
    || warn "openFPGALoader missing (needed only for one-wire loads)"
command -v iverilog >/dev/null && ok "iverilog: $(iverilog -V 2>&1 | head -1)" \
    || warn "iverilog missing (needed for simulation)"

for p in "$NEXTPNR_HIMBAECHEL" "$APICULA_FORK" "$PYDEPS"; do
    [[ "$p" == /tmp/* ]] && warn "$p is under /tmp and will be lost on reboot"
done

[[ $fail -eq 0 ]] && echo "toolchain OK" || echo "toolchain NOT ready"
exit $fail
