# shellcheck shell=bash
# Source this file: it puts the open GW5AST-138C toolchain on PATH.
#
#   source scripts/env.sh
#
# The toolchain lives in the project, not in a home directory: TANG_TOOLS
# defaults to <project>/toolchain, resolved from this file's own location so a
# moved checkout still works.  Override any location before sourcing:
#   TANG_TOOLS          the toolchain root             (default <project>/toolchain)
#   OSS_CAD_SUITE       oss-cad-suite bundle           (default $TANG_TOOLS/oss-cad-suite)
#   NEXTPNR_HIMBAECHEL  the fork's nextpnr binary      (default $TANG_TOOLS/nextpnr-gw5ast/nextpnr-himbaechel)
#   APICULA_FORK        the fork's apicula checkout    (default beside the project)
#   PYDEPS              extra Python packages (msgspec) (default $TANG_TOOLS/pydeps)
#
# Order matters: the suite's `environment` UNSETS PYTHONHOME, and nextpnr's
# embedded Python aborts without it, so PYTHONHOME is set after sourcing it.

_tt_here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
_tt_root=$(cd -- "$_tt_here/../../.." && pwd)
if [[ -z ${TANG_TOOLS:-} ]]; then
    if [[ -d $_tt_root/toolchain/oss-cad-suite ]]; then
        TANG_TOOLS=$_tt_root/toolchain
    elif [[ -d $(dirname "$_tt_root")/Tang-Build/toolchain/oss-cad-suite ]]; then
        # a toolchain shared by several sibling repositories
        TANG_TOOLS=$(cd -- "$(dirname "$_tt_root")/Tang-Build/toolchain" && pwd)
    else
        TANG_TOOLS=$_tt_root/toolchain
    fi
fi
: "${OSS_CAD_SUITE:=$TANG_TOOLS/oss-cad-suite}"
: "${NEXTPNR_HIMBAECHEL:=$TANG_TOOLS/nextpnr-gw5ast/nextpnr-himbaechel}"
: "${APICULA_FORK:=$(dirname "$_tt_root")/apicula}"
: "${PYDEPS:=$TANG_TOOLS/pydeps}"

if [[ ! -f "$OSS_CAD_SUITE/environment" ]]; then
    echo "env.sh: no oss-cad-suite at $OSS_CAD_SUITE (set OSS_CAD_SUITE)" >&2
    return 2 2>/dev/null || exit 2
fi

# shellcheck disable=SC1091
source "$OSS_CAD_SUITE/environment"
export PYTHONHOME="$OSS_CAD_SUITE"
export PYTHONPATH="$APICULA_FORK:$PYDEPS${PYTHONPATH:+:$PYTHONPATH}"
export TT_PY="$OSS_CAD_SUITE/py3bin/python3"
export NEXTPNR_HIMBAECHEL APICULA_FORK PYDEPS OSS_CAD_SUITE TANG_TOOLS
export TT_DEVICE="GW5AST-LV138PG484AC1/I0"
export TT_FAMILY="GW5AST-138C"
