---
name: tinytang-timing
description: Close timing on Tang Console 138K (GW5AST-138C) FPGA designs built with the open nextpnr-himbaechel flow. Use when a TinyTang core fails timing, when choosing or sweeping placement seeds, reading nextpnr critical-path reports, writing SDC clock constraints, or deciding whether a bitstream is safe to load.
---

# TinyTang timing closure

This skill builds on **tinytang-build**. `build.sh` already refuses to pack an
image that fails timing. This skill covers what to do then.

## The rule

**An image that fails timing on any clock, or has any hold violation, is never
loaded onto a board.** That includes "just to see", and it includes failures
of 0.1 ns.

An unclosed image can work cold and fail warm. It can pass a test and then
corrupt state an hour later. It turns every later debugging session into a
guessing game. If you need on-board data from a design that will not close,
lower the failing clock's frequency, both in the PLL and in the SDC, until it
closes.

## 1. Read the verdict

```bash
python3 ../tinytang-build/scripts/timing_check.py build/nextpnr.log --sdc top.sdc
```

- Only the **post-route** report counts. nextpnr prints a pre-route estimate
  first, which is often 10–30% optimistic. Both scripts here read only the part
  after the last `Routing complete`.
- Each `create_clock` in the SDC must show up at its rate. A clock timed at
  **12.00 MHz** is unconstrained: that is nextpnr's default. A constraint that
  matched nothing makes its domain "pass" at 12 MHz.
- A serializer bit clock (e.g. 371.25 MHz into OSER10 FCLK) has no
  register-to-register paths. It is reported as `note ... no register paths`.
  That is expected.
- **Without the patched chipdb, LUT1–3 paths are untimed.** Every Fmax you read
  is then optimistic, sometimes by 40%. Use the patched chipdb (see
  tinytang-build) before trusting any number.
- **Check which nextpnr actually ran.** A project's own build or sweep script
  may pick its nextpnr from its own environment file and fall back to an
  unpatched build with only a warning. That happened in TinyExult: a full
  eight-seed sweep closed every clock with 4 to 17% margin, then had to be
  redone because `NEXTPNR_HIMBAECHEL` pointed at the plain fork. The patched
  build keeps `genfix/chipdb.bba` beside the binary; if it is not there, or
  the log warns, rerun with `NEXTPNR_HIMBAECHEL` set to the patched binary
  before reading any number.
- **A warning is not enough: make the script refuse.** The note above did not
  stop it happening again. Four TinyExult sweeps later, three more sweeps
  (x4 to x6) ran on the fallback, and their images were deployed for a day.
  Those sweeps reported every clock closing on all 12 seeds. Fully timed,
  the next sweep closed `pclk` on 4 of 12 seeds and the bus clock on none,
  at 52–66 MHz against 75: a real failure the fallback had hidden.
  It was caught only because the numbers looked too good. A sweep's stderr
  is not kept, and the log does not name the binary. A build or sweep script
  must exit non-zero when its nextpnr is not the patched build. An
  environment variable that "should be set" is not a gate.
- **Recognise an untimed sweep from its numbers.** Compare each clock's
  post-route Fmax with the previous sweep's before believing a new result.
  These are the signatures of an unpatched timer:
  - every clock improves at once, including domains the change never
    touched;
  - a clock's Fmax repeats to the hundredth across different placements and
    netlists (TinyExult's 400 MHz `mclk` read 1242.24 MHz on two sweeps,
    against 761 to 798 MHz fully timed), because its real worst path is no
    longer seen;
  - the seed pass rate jumps from a few seeds to all of them.

  Untimed paths are not reported as failures, so an unpatched image may still
  hide real setup or hold violations.

## 2. Find the path

```bash
python3 scripts/critpath.py build/nextpnr.log            # every clock
python3 scripts/critpath.py build/nextpnr.log pclk       # one clock
```

It prints one line per hop, with the RTL line where it can find one, and then
the split:

- **Logic-dominated** (many levels, routing < 50%): the RTL does too much in
  one cycle. Seeds will not fix it.
- **Routing-dominated** (routing > 60%): the endpoints are far apart, or one
  driver has high fanout. Seeds help a little; floorplanning-style RTL changes
  help a lot.
- **Half-cycle paths are not in the summary.** nextpnr prints the worst path
  per clock pair. A path from one edge of a clock to the other edge of the
  same clock (into or out of a `DFFN`) never appears as its own line. Its
  Fmax figure says nothing about the half period such a path actually has.
  Time those paths yourself from a `--post-route` dump of routed delays.
  Include block-RAM input pins as endpoints: TinyExult's dump tool skipped
  them at first, so the `DFFN` → RAM hop went unchecked.
- **Cross-domain** paths are listed separately. nextpnr does not treat them as
  pass/fail, so they will not fail the build. Every one must end in a
  synchronizer or an async FIFO. Check this by hand.

Cell names in the report are synthesized names, e.g.
`enc2.q_DFFRE_Q_2_D_LUT3_F_I1_LUT2_F`:
- The prefix up to the first `_` segment is the RTL hierarchy (`enc2.q`).
- The suffix describes how yosys mapped it (`DFFRE` = flop with enable and
  reset, `LUT3`, `ALU` = carry chain).

## 3. Fix, in this order

1. **Seeds.** They are cheap but not a fix. Sweep 8–12 seeds:
   ```bash
   bash scripts/sweep.sh -o build/sweep -s 1-12 -- -t top -c top.cst -s top.sdc -- src/*.v
   python3 scripts/census.py build/sweep
   ```
   Synthesis runs once, then place and route fans out across seeds. The default
   parallelism is limited by free RAM: about 0.8 GB per job on a large design.

   Read the census:
   - **Median Fmax within ~3% of target**: a closing seed is a legitimate
     result. Ship its image.
   - **Median 5% or more short**: stop sweeping. Any seed that closes is luck,
     and it will stop closing after the next RTL change. Fix the RTL.

2. **Pipeline the logic-dominated path.** Add a register stage and move part of
   the condition a cycle earlier. Typical cases:
   - wide compares and adders feeding a mux;
   - a ready/valid handshake computed combinationally across modules;
   - address decode into a wide read mux.

   The rule of thumb on GW5AST at 100 MHz: about 4–5 LUT levels plus routing.

3. **Register module boundaries.** Register every input and output of a module
   that crosses the die, e.g. a perf counter block or a debug tap. One
   flop each way costs a cycle of latency and removes the route from the path.

4. **Cut fanout.** A single enable or reset driving hundreds of flops is a
   routing-dominated path. Duplicate the register, or pipeline the broadcast.

5. **Shrink.** `TT_SYNTH_EXTRA=-nowidelut` gives smaller LUT trees that place
   more tightly. Removing debug logic also frees placement room on a full
   device.

6. **Lower the clock.** This is a legitimate result. Lower the PLL output and
   the SDC period together.

**Hold violations** are rare and almost always come from a clock taken off
dedicated routing: a fabric-derived clock, or a PLL output forced onto general
routing. Fix the clock, not the data path. `clock_check.py` in tinytang-build
catches most of them.

When the clock cannot be fixed, fix the data path. On the GW5AST-138 the
HDMI PLL's outputs reach no global clock from any `PLL_R` site TinyExult
tried, so the 74.25 MHz pixel clock runs on general routing. It arrives at
block RAMs 0.75 to 1.5 ns after the flops that feed them. Launched on the
same rising edge, a RAM input changes before the RAM has taken its old value.
On the board this showed as:

- one-pixel faults in a line buffer;
- whole palette entries holding one bit of the entry written before them.

**On a clock with this much skew, the hold count does not choose the seed:
the board does.** TinyExult swept 36 seeds of one design, fully timed. Every
seed had at least one hold violation on the pixel clock, and the one seed
with none failed setup. The counts predicted nothing on the board in either
direction:

- A seed whose only violation was flop to flop broke the picture: -0.09 ns
  from bit 3 to bit 4 of the line buffer's write pointer, through the carry
  chain, with 1.07 ns of skew between two flops in the same tile. Write
  address bit 4 slipped, and the whole picture broke into 32-pixel blocks
  from the wrong place. The report had named exactly that bit.
- Seeds with 13 and 15 violations passed every board check.
- A seed with one violation, on a reset release that cannot matter, lost
  its HDMI audio packets while its picture was perfect.

So read each violation and judge it (a counter's carry is fatal; a reset
release usually is not), but accept an image only by measuring it on the
board: picture **and** sound, with checks proved against a known-bad and a
known-good capture (tinytang-load). Then fix the clock (below).

The registers that raced were not the RTL's at all. Yosys had inserted them
at the RAM pins to emulate read-first behaviour: the hold reports named
`..._mem.0.0_DIA_7_DFF_Q`. Read the source cell of a RAM hold violation in
the netlist before deciding which register to fix.

The fix is in RTL: launch every block-RAM input on that clock (write enable,
write address, write data and read address) from an **instantiated `DFFN`**
on the same clock. Also mark the memory `(* no_rw_check *)` so that Yosys puts
nothing between those registers and the RAM (tinytang-hdl §7). The RAM still takes on edge N+1 what was
computed on edge N, so nothing changes cycle for cycle. Each input then holds
for half a period after the RAM's edge, about 6.7 ns at 74.25 MHz, against
1.5 ns of skew. The cost is the other half: the path into the `DFFN` gets
half a period of setup.

On the board this removed the RAM races: no seed of 36 had a RAM hold, and
every seed's picture passed except the one with the write-pointer race. It
does nothing for flop-to-flop paths on the same skewed clock, such as a
counter's carry into its next bit or the HDMI transmitter's audio packets.
The data-path fix is a stopgap. The real fix is to get the clock onto the
global network. In this nextpnr fork a PLL output reaches it only through a
"clock-plane" wire that the chip database links to that PLL output
(`globals.cc`, `is_pll_plane_wire`), so check which PLL sites have one
before choosing where to place a PLL.

## 4. SDC for this flow

- Constrain **primitive pins**: PLL `CLKIN`/`CLKOUTn`, CLKDIV `CLKOUT`, or top
  `get_ports` for an external clock. Net names change in synthesis.
  `build.sh` moves a `get_ports` clock onto its IBUF output. Without that,
  logic clocked straight from the pin is unconstrained (tinytang-build §3).
- nextpnr does **not** derive a PLL's output frequency from its input.
  Constrain every PLL output and every CLKDIV output you use.

Example for a 720p HDMI core:

```
create_clock -name sys    -period 20     [get_pins {pll_27.pll/CLKIN}]
create_clock -name hdmi5x -period 2.6936 [get_pins {pll_hdmi.pll/CLKOUT0}]
create_clock -name pixel  -period 13.468 [get_pins {div.div5/CLKOUT}]
create_clock -name core   -period 10     [get_pins {pll_core.pll/CLKOUT0}]
```

## 5. Large designs

- Placement on a 60%-full GW5AST-138C takes 1–2 hours per seed. Don't babysit
  it. Check `tail -1 build/sweep/s*/nextpnr.log`, then come back.
- Look at block RAM and LUT RAM counts in `build/synth/cells.txt` before a
  sweep. Small RAMs (≤ 16 deep, or narrow) map to RAM16SDP4 LUT RAM. That is
  cheap and fast, but it spreads across the fabric. A memory you expected in
  BSRAM that shows up as hundreds of RAM16SDP4 needs a single clock and a
  registered read (see tinytang-hdl).
- Hard blocks have fixed sites, e.g. the PLLs and the hard CPU on the 138K.
  Logic that must talk to a fixed site at speed should be registered next to
  it.

## Scripts

- `scripts/sweep.sh -o base [-s 1-12] [-j N] -- <build.sh args>`: synth once, P&R per seed.
- `scripts/census.py base [base...]`: per-seed table, per-clock min/median/max, closing seeds, best margin. Exit 0 if any seed closes.
- `scripts/critpath.py nextpnr.log [clock]`: condensed critical paths with a logic/routing split and a hint.
