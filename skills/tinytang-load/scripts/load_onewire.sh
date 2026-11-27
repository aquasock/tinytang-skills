#!/usr/bin/env bash
# Load a bitstream into the FPGA's SRAM over the board's USB debugger
# ("one-wire" mode: cold power-up on the USB-C OTG cable alone, power input
# unplugged; the BL616 then enumerates as an FT2232, 0403:6010), bypassing
# TinyTang.
#
#   load_onewire.sh <core.fs> [tries]
#
# Volatile: the image is gone at power-off.  TinyTang is not running in this
# mode, so there is no shell, overlay, input or ROM loading; the core's UART
# pins are reachable on the FT2232's second channel (/dev/ttyUSB1, see
# /dev/serial/by-id/*if01*) for a host-side debug link.
#
# Exit 0 when openFPGALoader reports DONE.
set -uo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
fs="${1:?usage: load_onewire.sh <core.fs> [tries]}"
tries="${2:-3}"
[[ -f "$fs" ]] || { echo "no such file: $fs" >&2; exit 2; }
case "$fs" in *.bin) echo "one-wire loads the .fs; the .bin is only for tangload" >&2; exit 2 ;; esac
case "$fs" in *.UNTIMED.fs) echo "refusing $fs: it did not pass timing (see tinytang-timing)" >&2; exit 1 ;; esac
build_env="$here/../../tinytang-build/scripts/env.sh"
# shellcheck disable=SC1090
[[ -f "$build_env" ]] && source "$build_env" >/dev/null 2>&1
command -v openFPGALoader >/dev/null || { echo "openFPGALoader not found (oss-cad-suite)" >&2; exit 2; }
if ! lsusb 2>/dev/null | grep -q "0403:6010"; then
    if lsusb 2>/dev/null | grep -q "ffff:5454"; then
        echo "the board is in two-wire mode (TinyTang); use tang_console.py load <core.bin>," >&2
        echo "or unplug both cables and cold power-up on the OTG cable alone for one-wire" >&2
    else
        echo "no FT2232 (0403:6010): unplug both cables, then cold power-up on the OTG cable alone" >&2
    fi
    exit 2
fi

log="${fs%.fs}.load.log"
for ((i = 1; i <= tries; i++)); do
    openFPGALoader -c ft2232 "$fs" >"$log" 2>&1
    if grep -q "^DONE" "$log"; then
        echo "loaded $fs (attempt $i)"
        exit 0
    fi
    echo "attempt $i: no DONE" >&2
    grep -iE "error|fail|not found|timeout" "$log" | head -3 >&2
    sleep 2
done
echo "load failed after $tries attempts (log: $log).  Power-cycle the board and retry; a cold board" >&2
echo "that keeps failing usually means a bad USB cable or hub, not a bad image." >&2
exit 1
