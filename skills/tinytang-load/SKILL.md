---
name: tinytang-load
description: Load and run FPGA cores on a Sipeed Tang Console 138K, either through the TinyTang firmware's shell (two-wire: tangput + tangload over the ffff:5454 USB console) or straight into FPGA SRAM over the board's FT2232 debugger (one-wire: openFPGALoader). Use when deploying a .bin/.fs to the board, checking which core is running, talking to a core over the link UART, or when a load fails or a core does not answer.
---

# Loading cores on the Tang Console 138K

The board has a BL616 microcontroller in front of the FPGA. The firmware it
runs is chosen **at cold power-up**, and that choice decides how you load:

| Mode | How to get it | USB device | Load with | Image |
|---|---|---|---|---|
| **two-wire** | power input connected at power-up (plus the OTG cable to the host) | TinyTang console `ffff:5454`, `/dev/ttyACM0` | `tang_console.py load core.bin` | `.bin` |
| **one-wire** | **OTG cable alone**, power input unplugged | SIPEED USB Debugger, FT2232 `0403:6010`, `/dev/ttyUSB0/1` | `load_onewire.sh core.fs` | `.fs` |

- The two modes cannot run together. Switching means unplugging **both**
  cables and powering up again. Pulling the power cable from a running board
  changes nothing, because the OTG cable keeps it powered.
- Use the USB-C socket **labelled MCU**, not the one labelled FPGA. MCU is the
  FT2232 bridge and carries both JTAG and the USB-UART; the FPGA socket is bare
  pins, and nothing enumerates on it unless the loaded design implements a USB
  core. A host that sees no device on the FPGA socket has not found a board
  fault.
- The board can fall from two-wire into one-wire **by itself**: a core that
  hangs and floods the link UART (TinyExult saw an AE350 program stuck
  printing one byte at 5 Mbaud) made the TinyTang console disappear and the
  FT2232 enumerate, with nobody touching the cables. A remote power-cycle for
  unattended work needs the two-wire order: every contact open for a second,
  then ground and VBUS only for about 10 s while the board boots, then the
  data pair. The console is back about 20 s later.
- Check which mode you are in before doing anything:
  `lsusb | grep -E "ffff:5454|0403:6010"`. If neither shows, the board is off
  or the cable is charge-only.
- Every load goes to **SRAM** and is gone at power-off. Nothing here writes the
  FPGA's configuration flash. A small TangCore splash core lives there (core
  ID 0, blue screen) and comes back at every power-up.

**Never load an image that failed timing.** `build.sh` names those
`<top>.UNTIMED.fs/.bin`, and both scripts refuse them. An untimed image can
seem to work and then fail intermittently, which costs far more time than the
fix (see `tinytang-timing`).

## Two-wire: through TinyTang

```bash
S=../tinytang-load/scripts      # from a sibling skill; adjust to your install
python3 $S/tang_console.py load build/mycore.bin            # put, verify, tangload, probe
python3 $S/tang_console.py load build/mycore.bin --expect-id 0x42
python3 $S/tang_console.py probe                            # which core answers the link?
python3 $S/tang_console.py run ls /root/cores/console138k   # any shell command
```

`load` does four steps:
1. **Put.** `tangput <size> /root/cores/console138k/<name>.bin` streams the
   file to the SD card. The firmware prints `tangput: ready for N bytes`, then
   `tangput: wrote N bytes to ...`.
2. **Verify.** `tangget` reads the file back and the SHA-256 is compared.
   Skip with `--no-verify` only if you're short on time.
3. **Load.** `tangload <path>` programs the FPGA from the card. Success is
   `tangload: core loaded`; `tangload: failed` means the JTAG load did not
   finish (bad file, or a non-bitstream).
4. **Probe.** `fpga` asks the core for its ID over the link UART:
   `fpga: core N answering on UART1 at 2000000 baud`. `fpga: no answer`
   means the core loaded but does not implement the TinyTang link. Such a core
   runs, but has no overlay, controller input or ROM loading (see
   `tinytang-hdl` for the minimal link).

Cores go in `/root/cores/console138k/`, the directory the desktop menu lists.
Requires `pyserial` (`python3 -m pip install --user pyserial`). The console
runs at 115200 baud and the prompt is `# `.

Console rules:
- **Only one program may hold `/dev/ttyACM0`.** Close any terminal
  (minicom, screen, PuTTY) first. Two readers split the bytes and both fail.
- **The console's input goes to the running desktop.** While the desktop has
  focus, bytes the shell did not ask for are typed into it. Always go through
  the script; never `cat file > /dev/ttyACM0`.
- `query <hex>` sends a raw link frame through `fpgapipe`, which hands the
  console to the core until the port closes, and prints the reply.
  `query aa000101` asks for the core ID; the reply is `aa 00 02 01 <id>`.

## One-wire: straight to SRAM

```bash
bash $S/load_onewire.sh build/mycore.fs        # 3 tries, needs "DONE" from openFPGALoader
```

- Uses `openFPGALoader -c ft2232 <file.fs>` from oss-cad-suite (sourced from
  `tinytang-build/scripts/env.sh`). `openFPGALoader -c ft2232 --detect` should
  report idcode `0x0001081b` (GW5AST-138). `-b tangmega138k` is the board name
  Sipeed's examples use and is the portable form; `-c ft2232` selects the same
  cable explicitly.
- It takes the **`.fs`**. The `.bin` is TinyTang's packing and fails here.
- There is no shell, SD card or overlay: the image runs alone. This is the
  fastest build-load-measure loop, and the one to use when a measurement
  matters more than the desktop.
- The core's link UART appears on the FT2232's second interface,
  **`/dev/ttyUSB1`** (`/dev/serial/by-id/*if01*`), at 2 Mbaud. The core
  answers the same `AA 00 ...` frames as in two-wire mode, with nothing in
  between. Don't use `fpgapipe` here; it exists only on the TinyTang console.
- `/dev/ttyUSB0` is the JTAG channel. Bytes written to it echo back with
  `0xFA` before each one. That is not a reply.

## When a load fails

| Symptom | Likely cause | Do this |
|---|---|---|
| Script exits 2, "no TinyTang console" | board is in one-wire, off, or the desktop crashed | `lsusb`; use the mode the board is in |
| `tangput: bad path` / `cannot create` | directory missing on the card | `run mkdir /root/cores/console138k` |
| readback differs | USB or card error | retry; if it repeats, reseat the SD card |
| `tangload: failed` | not a bitstream, or a `.fs` renamed to `.bin` | rebuild; use the `.bin` `build.sh` wrote |
| `tangload: another tangload is running` | the desktop is loading a core | wait a few seconds and retry |
| loaded, `fpga: no answer` | core has no link, a wrong UART pin or baud, or a core held in reset | see `tinytang-hdl`; check the core's ID reply in simulation |
| one-wire: no `DONE` | cold board, a bad cable or hub | power-cycle (both cables out), retry, use a direct port |
| one-wire: `DONE` but nothing on HDMI | a clock or PLL problem in the design | check `build.sh`'s clock gate and the PLL lock; re-run `timing_check.py` |
| one-wire: `--detect` works but the UART silently delivers nothing after several loads | the FT2232's USB-UART wedges after roughly every other flash; JTAG is unaffected | unplug and replug the **MCU** cable, then re-run the probe. Do not rebuild or blame the image until you have |
| works warm, fails after a cold start | marginal timing or an init/reset bug | re-check timing with a seed sweep; test from cold before calling it done |
| a core's diagnostics never answer: the probe reads the same repeating frame (`aa 00 04 7f ...`) instead | the BL616 link is in a bad state after the board was handled or bumped | reboot the board in two-wire mode, then retry; it is not the image |
| two-wire console vanishes and the FT2232 appears, nobody touched the board | a hung core flooding the link can drop the board into one-wire on its own | cold power-up in the two-wire order (below); then find the hang, it is real |

**Checking the picture with a USB HDMI capture card.** Capturing
`/dev/video0` turns "the picture looks right" into a number. Use the card's
raw YUYV mode: MJPEG adds artefacts of its own. Watch for these traps:

- **Make sure the card has locked.** After a new bitstream, or when the core
  restarts its video, the card can take several seconds to lock. Until then it
  delivers black frames and its own "No Video" screen. TinyExult's first
  capture of a new image was nothing but those, and the fault counter read
  the card's text as faults. A checker must compare against content it knows
  the test screen has, such as each colour bar's expected colour, so that a
  capture with no signal fails outright.
- **Look for whole wrong areas, not only spikes.** A spike or blob counter
  misses a whole wrong palette entry: a full ramp step or bar of the wrong
  colour looks like legitimate content. Compare each step's colour with its
  neighbours (or with the known palette), and report only the step that
  deviates most, since one wrong step also skews its neighbours' averages.
- **Prove the checker both ways.** Keep one capture known to be faulty and
  one known to be clean, and check that the checker flags the first and passes
  the second before trusting a new verdict.
- **Record the sound too.** These capture cards also present the HDMI audio
  as a USB audio device (`arecord -l` lists it; 48 kHz stereo). Play a known
  tone, record it, and check the pitch, a steady level in every 100 ms window,
  and no run of exact digital zero. Trim to the tone itself, because the
  recording starts before the tone and outlasts it.

  A core's own FIFO counters cannot see this kind of loss. TinyExult had
  seeds that showed zero underruns and a perfect picture, yet their HDMI
  audio cut out about every half second. The ear caught it, and the
  recording measured it.

**Script the whole board gate.** One command should run, unattended: upload
with read-back, bring-up, each picture check and the audio check. Give it a
clear pass/fail per step. At two minutes a seed, screening many seeds is
cheap, and every candidate gets exactly the same test. Leave the operator's
own look and listen as the last step, not the only one.

**Warm and cold behave differently.** A design that only works after several
loads, or only after the board has been on for a while, has a real bug: a
reset that depends on the previous image, or marginal timing. Always test
the final image as the **first load after a cold power-up**.

## Files

- `scripts/tang_console.py`: two-wire console (`load`, `probe`, `put`, `get`,
  `run`, `query`). It finds `ffff:5454` automatically. Exit codes: 0 success,
  1 board-side failure, 2 no console.
- `scripts/load_onewire.sh`: one-wire SRAM load with retries and mode
  checks. It writes `<image>.load.log` beside the image.
