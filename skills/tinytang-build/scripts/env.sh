# shellcheck shell=bash
# Source this file: it puts the open GW5AST-138C toolchain on PATH.
#
#   source scripts/env.sh
#
# Override any location before sourcing:
#   OSS_CAD_SUITE       oss-cad-suite bundle           (default ~/oss-cad-suite)
#   NEXTPNR_HIMBAECHEL  the fork's nextpnr binary      (default ~/tools/nextpnr-gw5ast/nextpnr-himbaechel)
#   APICULA_FORK        the fork's apicula checkout    (default ~/tools/apicula)
#   PYDEPS              extra Python packages (msgspec) (default ~/tools/pydeps)
#
# Order matters: the suite's `environment` UNSETS PYTHONHOME, and nextpnr's
# embedded Python aborts without it, so PYTHONHOME is set after sourcing it.

: "${OSS_CAD_SUITE:=$HOME/oss-cad-suite}"
: "${NEXTPNR_HIMBAECHEL:=$HOME/tools/nextpnr-gw5ast/nextpnr-himbaechel}"
: "${APICULA_FORK:=$HOME/tools/apicula}"
: "${PYDEPS:=$HOME/tools/pydeps}"

if [[ ! -f "$OSS_CAD_SUITE/environment" ]]; then
    echo "env.sh: no oss-cad-suite at $OSS_CAD_SUITE (set OSS_CAD_SUITE)" >&2
    return 2 2>/dev/null || exit 2
fi

# shellcheck disable=SC1091
source "$OSS_CAD_SUITE/environment"
export PYTHONHOME="$OSS_CAD_SUITE"
export PYTHONPATH="$APICULA_FORK:$PYDEPS${PYTHONPATH:+:$PYTHONPATH}"
export TT_PY="$OSS_CAD_SUITE/py3bin/python3"
export NEXTPNR_HIMBAECHEL APICULA_FORK PYDEPS OSS_CAD_SUITE
export TT_DEVICE="GW5AST-LV138PG484AC1/I0"
export TT_FAMILY="GW5AST-138C"
