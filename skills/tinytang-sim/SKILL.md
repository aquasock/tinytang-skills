---
name: tinytang-sim
description: Simulate and verify Verilog/SystemVerilog for TinyTang FPGA cores (Tang Console 138K, GW5AST) with Icarus Verilog, Verilator lint and gate-level simulation of the yosys netlist. Use when writing a testbench, running a regression of benches, adding mutation tests, checking a block before synthesis, or debugging a sim/hardware mismatch.
---

# TinyTang simulation

Simulate first. A place-and-route run of a large core takes 1–2 hours, and a
bench takes seconds. Every block that holds state gets a self-checking bench
before it goes into a build.

Tools, all in oss-cad-suite (`source ../tinytang-build/scripts/env.sh`):
- `iverilog -g2012` and `vvp`: the simulator.
- `verilator --lint-only -Wall`: lint.
- `gtkwave` or `surfer`: waveforms.

## 1. The bench contract

A bench is self-checking. Waveforms are for debugging, never for passing.

- It prints exactly one `RESULT: PASS` or `RESULT: FAIL` line, then
  `$finish`.
- It has a **watchdog** that prints `RESULT: FAIL`. A hang is then a failure,
  never a silent timeout.
- It compares the DUT against a **reference model** written in plain
  behavioural code: queues, arrays, `$random`. Never compare against the RTL
  itself.
- It counts checks, and **fails if it made 0 checks**. It also fails if the
  stimulus never reached the interesting states, e.g. a FIFO that never
  filled.
- It uses `$random(seed)` with a `+seed=N` plusarg, so a failure can be
  reproduced.

`templates/tb_fifo.v` is the pattern. Copy it.

Inputs change on the falling edge, and the model samples at the rising edge
exactly as the DUT does. When a known-good DUT fails the bench, suspect the
model first. The template's first draft popped before checking the room for a
push, and so accepted a write the DUT correctly rejected.

## 2. Mutants: prove the bench can fail

A bench that cannot fail is worthless. For every real check, add a mutant to
the DUT:

```verilog
`ifdef MUTANT_FULL
    assign full = 1'b0;                 // the bug the bench must catch
`else
    assign full = ...;                  // the real logic
`endif
```

List it in the manifest with expectation `FAIL`. If a mutant ever passes, the
bench does not test what it claims, and `run_benches.sh` reports it. Good
mutants are off-by-one bounds, swapped pointers, a dropped enable, and an
inverted handshake. Plant them where a real bug would go.

**A bug found on the board becomes a bench and a mutant.** Before fixing it,
add the bench case that provokes it (the timing or state the board was in)
and keep the old behaviour as a mutant. The mutant must fail and the fix
must pass. That proves both the diagnosis and the fix. TinyExult's DDR3
hand-over race was confirmed this way: a bench that hands over in the middle
of a read pass, with the old immediate switch as `MUT_HAND`, failed on the
arbiter's own "a word returned with no read open" check.

**A hold fix can be proved in simulation too.** A zero-delay simulator shows
no hold race. Model the board's skew instead: under a define, clock the RAMs
(or whatever block the clock reaches late) from a delayed copy of the clock,
`assign #1 ram_clk = clk;`. Keep the old launch as a mutant. Then:
- the fixed design must pass with the skew;
- the mutant must pass without it, which shows it really is the old design;
- the mutant must fail with it.

In TinyExult's video bench the old launch failed at once under 1 ns of skew:
each RAM took an address that had already moved on, so every pixel came out
as its neighbour's.

A mutant that trips `$fatal` or an assertion exits non-zero under Verilator
(it reports `$stop`). In a `set -e` script that aborts the run instead of
counting as the expected failure: run mutants with `|| true` and judge them
by their log.

## 3. Run a regression

```bash
bash scripts/run_benches.sh tb/benches.txt [-o build/sim] [-t 120] [-k name] [-j N]
```

```
# name          expect  iverilog arguments (relative to the manifest)
fifo            PASS    tb_fifo.v fifo.v
fifo_mut_full   FAIL    -DMUTANT_FULL tb_fifo.v fifo.v
%synth          fifo    fifo.v
fifo_gate       PASS    -DGATE tb_fifo.v @OUT@/fifo_syn.v @CELLS_SIM@
```

Exit 0 only when every row matched. Run it before every build, and keep the
manifest in the repo.

**Keep a regression short enough to run during development.** A rough
budget is 10 to 25 minutes of wall time, and never longer than a seed sweep.
`run_benches.sh` runs the bench rows in parallel, one simulator each, `-j` at a
time (the CPU count by default). It runs the `%synth` rows first, in order,
because gate-level rows depend on them. Do the same in a project's own bench
script.
TinyExult's video bench runs nine full 720p frames, about 25 minutes for each
passing case in Icarus. Run one after another, its cases took 94 minutes; in
parallel, the same script took 28 minutes, even while a seed sweep shared the
machine.
If a single case is still too long, test fewer frames per case before
cutting cases.

Do not edit a shell script while it is running. Bash reads a script as it
executes, so an edit can change what the running copy does next. Wait for the
run to finish.

## 4. Gate-level simulation (sim vs synthesis)

The `%synth` row runs `synth_gowin` on the RTL. The next row simulates the
resulting netlist with yosys' Gowin cell models. It catches what RTL
simulation cannot:
- Yosys turning x into constants. Regs with no reset and no initializer are x
  in simulation, and yosys may optimize logic that depends on them into a
  constant.
- Latches from incomplete `always @*` blocks.
- `initial` values that synthesis dropped.
- Different read-during-write behaviour after RAM inference.

A post-synthesis netlist has no parameters, so guard the instance with
`` `ifdef GATE `` (see the template). It is slower than RTL simulation, so run
it on the block under test, not on a whole SoC.

yosys ships no simulation models for Gowin block RAM (`DPB`, `SDPB`,
`DPX9B`...; `cells_xtra` holds empty stubs), so a gate row for a design with
BSRAM fails with "Unknown module type". Pass `-nobram` to that synthesis:
`%synth top top.v | -nobram`. Check the real RAM mapping separately with
`build.sh --synth-only` and the cell counts in its `synth.log`.

The `%synth` step uses `-noiopads`: a block's netlist must not contain
IBUF/OBUF pads (they also crash Icarus 12's code generator).

### When the board disagrees with the bench

The `%synth` row only compares two simulations. When the board misbehaves and
the bench passes with the same inputs, do not guess: record the real stimulus
and replay it.

1. **Record** every input the design sees on the board, with a cycle stamp, as
   the design runs (a small ring buffer in fabric, dumped over the link when
   the fault fires).
2. **Replay** the same sequence into the RTL and into the `%synth` netlist, and
   report the **first cycle where they differ**. That cycle names the block
   that synthesis changed, and it is usually earlier than the cycle you saw
   fail.
3. **Hash stages** on the board: send a checksum of each pipeline stage over
   the link every N frames. Compare the stage hashes with the replayed run to
   find the first stage that diverges, which is cheaper than one probe per
   signal and works when the design is too full to route more debug taps.

A mismatch that survives an identical replay is a synthesis change, not a
stimulus problem, so fix it in the RTL idiom the synthesiser mis-reads rather
than by adding registers around the symptom. Conversely, if the replay does
not reproduce the fault, the missed input is the bug: reset ordering, an
uninitialised reg, or something arriving from another clock domain.

## 5. Clocks, PLLs and Gowin primitives

- **Do not simulate PLLs.** Keep all PLL, CLKDIV and OSER10 instances in one
  small clocks/IO module. Test the logic below it, with the bench generating
  each clock directly (`always #(P/2) clk = ~clk;`).
- To check a clock-domain crossing, give the clocks **unrelated periods**, e.g.
  13.468 ns and 10.0 ns, never multiples of each other. Run several seeds with
  different start phases. Exact ratios hide CDC bugs.
- If a block must instantiate a primitive (BSRAM `SDPB`, `ALU54D`, `OSER10`),
  compile with `@CELLS_SIM@`. Check the primitive's port order against
  `$(yosys-config --datdir)/gowin/cells_sim.v`, not vendor documentation.
- `$readmemh` paths are relative to the directory vvp runs in.
  `run_benches.sh` runs from the manifest's directory.

## 6. Lint

```bash
verilator --lint-only -Wall -Wno-DECLFILENAME rtl/block.v
```

Fix these every time, because each has caused real hardware failures:
- `WIDTH`: a truncated or extended assignment.
- `CASEINCOMPLETE`: a latch in combinational code.
- `MULTIDRIVEN`: two processes driving one signal; yosys picks one silently.
- `BLKSEQ`: a blocking assignment in a clocked block.
- `UNDRIVEN`.

Add `` `default_nettype none `` at the top of every file, so that a typo
becomes an error instead of a new 1-bit wire.

## 7. When hardware and simulation disagree

In order:
1. **Timing.** Was the image fully closed? See tinytang-timing.
2. **Reset and init.** Check the gate-level simulation and the synth log for
   `no driver` and `setundef`.
3. **CDC.** Rerun the bench with unrelated clock periods.
4. **Bench assumptions.** Compare against what the real peripheral does, e.g.
   the BL616 link's timing (see tinytang-hdl).

## Files

- `scripts/run_benches.sh`: manifest runner with mutants, gate-level rows and a watchdog.
- `templates/tb_fifo.v`, `templates/fifo.v`, `templates/benches.txt`: a working example of everything above.
