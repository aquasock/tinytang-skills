---
name: tinytang-build
description: Build FPGA bitstreams for the Sipeed Tang Console 138K (Gowin GW5AST-138C) with the open toolchain (yosys + nextpnr-himbaechel + apicula forks), for TinyTang cores. Use when installing or checking the toolchain, synthesizing, placing and routing, packing a .fs/.bin, or when yosys, nextpnr or gowin_pack fails on a GW5AST design.
---

# TinyTang open-flow build

The Tang Console 138K's FPGA is a **GW5AST-LV138PG484AC1/I0** (family
**GW5AST-138C**). Mainline nextpnr and apicula do not support it. The flow uses
the **aquasock forks** (branch `epic/gw5ast138c`) plus yosys from oss-cad-suite.

```
sources --yosys synth_gowin--> netlist.json --nextpnr-himbaechel--> pnr.json
        --apycula.gowin_pack--> core.fs --fs2bin.py--> core.bin (for tangload)
```

Never hand-roll this pipeline. Use `scripts/build.sh`. It runs every gate
below and refuses to produce an image that would be silently broken.

## 1. Toolchain

Check first. Everything below assumes this prints `toolchain OK`:

```bash
bash scripts/check_toolchain.sh
```

`scripts/env.sh` is sourced by every script. Override its defaults with
environment variables:

| Variable | Default | What |
|---|---|---|
| `TANG_TOOLS` | `<project>/toolchain` | the toolchain root; everything below sits in it |
| `OSS_CAD_SUITE` | `$TANG_TOOLS/oss-cad-suite` | yosys, python, iverilog, openFPGALoader |
| `NEXTPNR_HIMBAECHEL` | `$TANG_TOOLS/nextpnr-gw5ast/nextpnr-himbaechel` | fork binary; chipdb must be at `share/himbaechel/gowin/` beside it |
| `APICULA_FORK` | the fork checkout beside the project | containing `apycula/GW5AST-138C.msgpack.xz` |
| `PYDEPS` | `$TANG_TOOLS/pydeps` | extra Python packages (`msgspec`) |

**Put the toolchain inside the project, not in a home directory.** A home
directory is outside version control: a machine migration, a backup or a
reinstall silently loses it, and scripts that default there keep working for
months and then break all at once for everyone. Keep `toolchain/` beside the
project and gitignore it (it is large and machine-local), or point `TANG_TOOLS`
somewhere shared by several projects — but name it from the project's own
location, so a moved checkout still resolves:

```bash
tang_tools=${TANG_TOOLS:-$(cd -- "$(git -C "$(dirname "${BASH_SOURCE[0]}")" \
    rev-parse --show-toplevel)/../Tang-Build/toolchain" && pwd)}
```

Resolve from the repository root with `git rev-parse --show-toplevel` rather
than counting `../` from the script, or a script two directories deep silently
resolves one level short.

Missing pieces? Install them like this, with `TANG_TOOLS` set to the directory
chosen above. Keep everything out of `/tmp`, because it is wiped on reboot.

```bash
# yosys and friends
curl -sL $(curl -s https://api.github.com/repos/YosysHQ/oss-cad-suite-build/releases/latest \
  | grep -o 'https://[^"]*linux-x64[^"]*\.tgz' | head -1) | tar xz -C "$TANG_TOOLS"
# the forks
mkdir -p "$TANG_TOOLS" && cd "$TANG_TOOLS"
git clone -b epic/gw5ast138c https://github.com/aquasock/apicula.git
git clone -b epic/gw5ast138c https://github.com/aquasock/nextpnr.git nextpnr-src
pip install --target "$TANG_TOOLS/pydeps" msgspec
# device database (needs Gowin IDE 1.9.11.03 installed once, for its data files)
cd "$TANG_TOOLS/apicula" && GOWINHOME=/path/to/gowin PYTHONPATH=. python3 -m apycula.chipdb_builder \
    GW5AST-138C -o apycula/GW5AST-138C.msgpack.xz
# nextpnr (PYTHONPATH must be EXPORTED: the chipdb is generated from apicula at build time)
export PYTHONPATH="$TANG_TOOLS/apicula"
cmake -S "$TANG_TOOLS/nextpnr-src" -B "$TANG_TOOLS/nextpnr-gw5ast" -DARCH=himbaechel -DHIMBAECHEL_UARCH=gowin \
    -DHIMBAECHEL_GOWIN_DEVICES=GW5AST-138C -DCMAKE_BUILD_TYPE=Release -DPython3_EXECUTABLE=python3
make -C "$TANG_TOOLS/nextpnr-gw5ast" nextpnr-himbaechel -j$(nproc)
```

cmake must print `Enabled Himbachel-Gowin devices: GW5AST-138C`. If it does
not, check the spelling of `HIMBAECHEL` in your command.

### Patched chipdb (strongly recommended)

The fork's chipdb has two timing holes:
- **LUT1/LUT2/LUT3 have no timing arcs.** Every path through them goes untimed,
  and Fmax is reported far too high.
- **LUT RAM data inputs have no setup check.**

One real design reported "100 MHz PASS". With the arcs present it was 53–60 MHz.
Build a patched copy once:

```bash
NEXTPNR_SRC="$TANG_TOOLS/nextpnr-src" NEXTPNR_BUILD="$TANG_TOOLS/nextpnr-gw5ast" \
    APICULA_FORK="$TANG_TOOLS/apicula" \
    bash scripts/build_patched_chipdb.sh "$TANG_TOOLS/nextpnr-gw5ast-arcs"
export NEXTPNR_HIMBAECHEL="$TANG_TOOLS/nextpnr-gw5ast-arcs/nextpnr-himbaechel"
```

The script first proves that the unpatched generator reproduces your installed
chipdb exactly. Only then does it apply `scripts/nextpnr_arcs.patch`.

## 2. Build

```bash
bash scripts/build.sh -t top -c board.cst -s clocks.sdc -o build/ [-S seed] \
    [-D NAME=val] [-I incdir] -- src/*.v
```

Outputs in `build/`: `top.fs`, `top.bin`, `SHA256SUMS`, `build-info.txt`,
`nextpnr.log`, `timing.txt`, `cells.txt`, `synth.log`.

Exit codes:
- **0**: shippable.
- **1**: a gate failed. Read the `BUILD FAILED:` line.
- **2**: usage or toolchain problem.

Hooks:
- `TT_SYNTH_EXTRA="-nowidelut"`: smaller and faster to place. Try it when
  placement struggles.
- `TT_NEXTPNR_EXTRA=...`: extra nextpnr arguments.
- `TT_YOSYS_READ="..."`: replaces the read step entirely. A last resort; prefer
  `--slang`.

A minimal 720p HDMI design builds in about 40 s. A 60%-full design takes 1–2
hours per seed.

### Gates (what `build.sh` refuses, and why)

| Gate | Why it is fatal |
|---|---|
| `multiple conflicting drivers` in synth log | Yosys picks one driver silently. Cause: a signal assigned in two `always` blocks, or a non-`automatic` function called from two processes (static functions share storage). |
| `is used but has no driver` | Yosys treats it as x, and `opt` deletes logic built on it. Fix it, or pass `--allow-undriven` if it is truly intentional. |
| `found logic loop` | A combinational loop. |
| `clock_check.py`: a LUT/MUX/ALU drives a clock pin | Gated or derived clocks made of fabric logic get no clock network and no valid timing. Use a clock enable, a PLL, or a CLKDIV instead. |
| Constraint matched nothing | `Info: Cell X not found` (CST) and `get_nets ... matched no objects` (SDC) are not errors in nextpnr. A misspelled `IO_LOC` leaves a pin floating. |
| Any clock FAIL, or any hold violation | Timing not closed. See **tinytang-timing**. |
| An SDC clock rate never applied | `get_ports` with a bad name is **completely silent**. The domain is then timed at nextpnr's 12 MHz default and "PASSES". |
| Clock timed at 12.00 MHz | Same thing, caught from the other side: an unconstrained clock. |
| `apycula resolves to ... not the fork` | oss-cad-suite ships a stock apicula. With a wrong `APICULA_FORK`, Python silently imports it instead, and it packed one design "OK" while failing on another. |

`--pack-anyway` writes `top.UNTIMED.fs` for bench experiments. **Never deploy an
image that has not passed timing on every clock**, not even "just to look". It
can work cold and fail warm, or work for an hour and then corrupt state.

## 3. Constraints

**CST** (pins and placement). Names are the *flattened* netlist names
(`inst.subinst`):

```
IO_LOC  "sys_clk" V22;  IO_PORT "sys_clk" IO_TYPE=LVCMOS33;
INS_LOC "pll_27.pll" PLL_R[1];
```

See **tinytang-hdl** `references/board.cst` for the full pin map.

**SDC** (clocks). **Constrain primitive pins, not nets.** Yosys renames nets.
The names you see in nextpnr's log, such as `tmds[3]`, are whatever the net
ended up called.

```
create_clock -name sys      -period 20     [get_pins {pll_27.pll/CLKIN}]
create_clock -name hdmi5x   -period 2.6936 [get_pins {pll_hdmi.pll/CLKOUT0}]
create_clock -name pixel    -period 13.468 [get_pins {div.div5/CLKOUT}]
```

nextpnr does **not** propagate clocks through a PLL or CLKDIV. Constrain every
PLL output and every CLKDIV output that you use.

`[get_ports {sys_clk}]` is fine for a clock pin. On its own, nextpnr would
constrain only the pad side of the IBUF that yosys inserts, and logic clocked
directly from the pin would be timed at 12 MHz. `build.sh` runs
`sdc_ports.py`, which rewrites each `get_ports` clock to the IBUF's `/O` pin.
The result is in `out/clocks.sdc`, and the log line is
`sdc: clock on port sys_clk -> pin ...`.

A serializer bit clock that only reaches OSER10 FCLK pins has no
register-to-register paths. `timing_check.py` reports it as
`note ... no register paths`. That is fine. It is wrong if logic runs on that
clock.

## 4. SystemVerilog, and RTL written for the vendor flow

Plain `read_verilog -sv` handles most SystemVerilog. For packages, interfaces,
structs or anything yosys rejects, add `--slang`:

```bash
bash scripts/build.sh --slang -t top -c x.cst -s x.sdc -o build -- src/*.sv src/*.v
```

`--slang` does the fiddly parts for you:
- It feeds slang the Gowin cell library with `specify` blocks stripped.
- It removes cells_xtra's body-less `LUT5`.
- It **blackboxes every primitive the sources instantiate**. slang silently
  drops an instance of a primitive that is declared but not blackboxed. That
  happened once, and the result was undriven serializer outputs.

It also always passes `--single-unit`, so a `` `define `` in one file reaches
the next, as in the vendor flow.

RTL written for Gowin's IDE often relies on every flop powering up at 0, and on
undriven wires being 0. Yosys treats both as x, and `opt` will fold logic built
on them into constants. A real case: a busy flag OR became constant 1 and hung
the core. Symptoms are `is used but has no driver` warnings, or logic that
vanishes from `cells.txt`. Add `--setundef` to zero them, and only after
reading which wires are affected.

## 5. Errors seen in practice

| Symptom | Cause / fix |
|---|---|
| `no BELs remaining to implement cell type 'PLL'` | Using the oss-cad-suite nextpnr or apicula DB. They lack GW5AST PLL/HCLK data. Use the forks. |
| `KeyError` in `get_simple_pip_fuses` during pack | nextpnr's chipdb and apicula's database are from different revisions. Rebuild nextpnr against your apicula checkout. |
| `ModuleNotFoundError: encodings` / Python crash in nextpnr | `PYTHONHOME` not set after sourcing oss-cad-suite. `env.sh` does this; source it. |
| gowin_pack: `FVCO ... outside the GW5AST-138C permitted range` | VCO = FCLKIN / IDIV × FBDIV × MDIV must be 650–1300 MHz. The only exceptions are four (Fpfd, VCO) points measured from vendor bitstreams: 50/1350, 50/2000, 27/1485, 27/1809 MHz (exact match). Recompute the dividers; see **tinytang-hdl**, "Clocks". |
| `Failed to route net ... using dedicated routing` | A warning only. A PLL output went onto general routing. That is fine for moderate clocks (74.25 MHz worked). Check that timing still passes. |
| Only one CLKDIV gets a global clock | A fork limit. Drive a second divided clock from a PLL output instead. |
| Image built fine but nothing happens on the board | Check `INS_LOC` names against the netlist (`build/top.json`). Check that the PLL lock reaches your reset. Check that the core answers the TinyTang link (see **tinytang-hdl**). |

## Scripts

- `scripts/env.sh`: toolchain environment. Source it.
- `scripts/check_toolchain.sh`: verify an install.
- `scripts/build.sh`: synth → gates → pnr → timing → pack.
- `scripts/timing_check.py nextpnr.log [--sdc x.sdc] [--allow-hold]`: judge a log on its own.
- `scripts/clock_check.py netlist.json [--allow NET]`: fabric logic in clock paths.
- `scripts/sdc_ports.py netlist.json in.sdc out.sdc`: move `get_ports` clocks onto the input buffer's output.
- `scripts/fs2bin.py in.fs out.bin`: `.fs` to the raw `.bin` that `tangload` and Gowin tools take.
- `scripts/build_patched_chipdb.sh out-dir`: chipdb with LUT1–3 and LUT RAM timing arcs.
