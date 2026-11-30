---
name: tinytang-hdl
description: Write Verilog for TinyTang FPGA cores on the Sipeed Tang Console 138K (GW5AST-138) - board pins, the TinyTang link UART (core ID, ROM load, joystick, custom frames), PLL clocking, HDMI/DVI output with OSER10, power-on reset, BRAM inference and the RTL rules that keep the open toolchain happy. Use when starting a new core, adding clocks or video, integrating with the TinyTang firmware, or reviewing RTL before a build.
---

# TinyTang HDL

A TinyTang core is a bitstream for the Tang Console 138K. It is loaded into the
FPGA by the TinyTang firmware and talks back to it over a UART link. This skill
covers writing the RTL. The sibling skills cover the rest:

| Step | Skill |
|---|---|
| synthesis, PnR, pack, `.cst`/`.sdc` syntax, toolchain errors | **tinytang-build** |
| reading the timing report, closing timing | **tinytang-timing** |
| testbenches, mutants, gate-level sim, lint | **tinytang-sim** |
| putting the bitstream on the board | **tinytang-load** |

## 1. Start from the templates

| File | What it is |
|---|---|
| `templates/tinytang_link.v` | The link core: UART, frame parser, ID reply, overlay flag, ROM load, joystick, generic RX/TX port. MIT. |
| `templates/link_demo_top.v` (+ `.cst`, `.sdc`) | A minimal complete core using the link: POR, ROM in BRAM, echo frame, status frame. Copy this to start. |
| `templates/tt_pll.v` | One hard PLL with every unused port tied off. |
| `templates/tb_*.v`, `benches.txt` | Benches for the above. Run them with `tinytang-sim`'s `run_benches.sh`. |
| `references/board.cst` | Every board pin we have verified. Copy only the lines you use. |
| `references/link-protocol.md` | The link wire protocol, command tables and the core-ID registry. |

```bash
cp templates/{tinytang_link.v,link_demo_top.v,link_demo.cst,link_demo.sdc,tt_pll.v} mycore/
bash ../tinytang-sim/scripts/run_benches.sh templates/benches.txt   # must print 0 bad
```

## 2. Board

Device `GW5AST-LV138PG484AC1/I0`. There is a 50 MHz oscillator on **V22**, and
every other clock comes from a PLL. `references/board.cst` lists the button,
HDMI, link UART, I2C, PMODs, SDRAM header and DDR3.

- Copy **only** the pins your top-level port list uses. `build.sh` refuses any
  constraint that matches nothing, because nextpnr would otherwise only log it
  and leave the pin floating.
- The dock's USB-A port 1 (D+ H13, D- G13) goes straight to the FPGA, and
  TinyTang cores use it as I2C (SDA = D+, SCL = D-) for a Wii Classic
  controller and a DS3231 RTC. It is open-drain: drive `0` or `z`, never `1`
  (`assign sda = sda_low ? 1'b0 : 1'bz;`), with `PULL_MODE=UP`.
- The button `s1` is active low and needs `PULL_MODE=UP`.

## 3. The TinyTang link

The firmware identifies the core, shows its overlay and streams ROMs over a
UART (link_rx **V14**, pull-up; link_tx **U15**; 2 Mbaud 8N1). The full
protocol is in `references/link-protocol.md`. Wiring rules:

- **Give the link its own reset** (POR only). The core's reset is
  `core_rst = por | loading`. If the link were held in reset while `loading`,
  it could never finish the load that releases it.
- **Pick a unique `CORE_ID`** from the registry in `link-protocol.md`. `0x7f`
  is the template default. Do not ship with it.
- `CLK_HZ` must be the clock you actually feed the link. It sets the baud
  divider, and the generate block refuses `DIV < 8`, i.e. clocks below
  16 MHz at 2 Mbaud.
- Custom frame types start at `0x40`. Everything below is reserved by the
  firmware.

Interface timing. The bench pins these down, so do not guess:

- `rx_start`, `rx_valid`, `rx_end`, `rom_we` and `tx_done` are one-cycle
  pulses.
- `rx_end` arrives **on the same cycle** as the last `rx_valid`. For an empty
  frame it arrives on the same cycle as `rx_start`. Count bytes
  combinationally (`link_demo_top.v`: `ecount_now`), or you lose the last one.
- After a load, `rom_addr` equals the number of bytes loaded.
- `tx_byte` is sampled **2 clocks** after `tx_idx` changes. That is enough for
  a registered BRAM read plus one mux register.
- An ID request is answered after any frame already being sent, never inside
  it.

Neither the link template nor the demo has run on hardware yet; both are
verified in RTL and gate-level simulation only. Treat the first board bring-up
as a test.

## 4. Clocks

Use `templates/tt_pll.v`. The raw `PLL` primitive has ~45 ports, and all of them
must be tied.

```
Fpfd    = FCLKIN / IDIV           19 .. 81.25 MHz
FVCO    = Fpfd * FBDIV * MDIV     650 .. 1300 MHz
CLKOUTn = FVCO / ODIVn            <= 1000 MHz
```

`gowin_pack` (the patched apicula) refuses a VCO outside 650–1300 MHz. The
only exceptions are four points read out of vendor bitstreams, which must match
exactly (Fpfd/FVCO): **50/1350, 50/2000, 27/1485, 27/1809**.

Known-good configurations, all of which have run on the board:

| Purpose | `FCLKIN` | `MDIV` | `ODIV` | Outputs |
|---|---|---|---|---|
| 27 MHz reference for HDMI | "50" | 27 | ODIV0 50 | 27 (VCO 1350) |
| 720p60 HDMI (chained from 27) | "27" | 55 | ODIV0 20, ODIV1 4 | 74.25 pixel, 371.25 serial (VCO 1485) |
| 75 MHz | "50" | 15 | ODIV0 10 | 75 (VCO 750) |
| DDR3 400 MHz | "50" | 16 | ODIV0 2 | 400 (VCO 800) |

Rules:

- Pin each PLL with `INS_LOC "<inst>.pll" PLL_R[n];`. The `.pll` suffix is the
  primitive instance inside `tt_pll`. Two PLLs need two different sites.
- Give **every PLL or CLKDIV output** a `create_clock` in the SDC, on the
  primitive pin. nextpnr does not propagate clocks through them:
  `create_clock -name pix -period 13.468 [get_pins {u_pll.pll/CLKOUT0}]`.
  For the 50 MHz pin itself, `[get_ports {sys_clk}]` works: `build.sh` moves
  it onto the input buffer's output.
- Only one `CLKDIV` fits on the global clock network with this toolchain. If
  you need a pixel clock and a 5x clock, take both from one PLL's
  `CLKOUT0`/`CLKOUT1` (the table above), not from a `CLKDIV`.
- Never clock flops from LUT logic, a counter bit or `negedge`. Use a clock
  enable instead. `build.sh` refuses a LUT-driven clock. There is one
  exception: a falling-edge register on a real clock net, which must be an
  instantiated `DFFN` (§7, block RAM on a general-routed clock).
- Hold each clock domain in reset until `lock`, then release it synchronously
  a few cycles later:
  `always @(posedge pix or negedge lock) if (!lock) r <= 4'hf; else r <= r >> 1;`
  `wire pix_rst = r[0];`
- That generator is the only place for an asynchronous reset. **Every other
  register resets synchronously** from the generator's output
  (`always @(posedge clk) if (rst) ...`). nextpnr times an asynchronous clear
  or preset as a combinational path through the register, from the reset
  source onward. One such register on a bus therefore puts the reset
  generator at the head of the bus clock's critical path:
  - TinyVCMI's bus clock went from 68.9 MHz to 83–95 MHz when it switched to
    synchronous resets.
  - TinyExult's bus clock then fell back to 52–66 MHz, against 75 MHz, when a
    copied audio unit brought `always @(posedge clk or negedge resetn)` with
    it.

  Check RTL copied from another core for this; the netlist shows it as
  `DFFCE`/`DFFPE` cells.
- Cross domains only through a 2-flop synchronizer (single bits) or an async
  FIFO with Gray pointers (buses). Never sample a multi-bit bus directly.

## 5. HDMI / DVI

Send DVI: TMDS video with no data islands. Every HDMI sink accepts it. Each of
the 4 lanes is one `OSER10` into one `ELVDS_OBUF`:

```verilog
OSER10 ser (.Q(q), .D0(w[0]), .D1(w[1]), .D2(w[2]), .D3(w[3]), .D4(w[4]),
            .D5(w[5]), .D6(w[6]), .D7(w[7]), .D8(w[8]), .D9(w[9]),
            .PCLK(pix), .FCLK(pix5), .RESET(1'b0));   // D0 goes out first
ELVDS_OBUF obuf (.I(q), .O(tmds_p), .OB(tmds_n));
```

- `FCLK` is 5x `PCLK`, and both come from the same PLL (720p: 74.25 / 371.25 MHz).
- **Send the clock lane through its own OSER10 with `w = 10'b0000011111`.**
  Routing the pixel clock straight into the buffer glitched once the board was
  warm.
- Leave `RESET` tied low. Gate the TMDS words with `pix_rst` instead.
- Pins: `IO_TYPE=LVCMOS33D PULL_MODE=NONE`, and list both `_p` and `_n` in the
  `.cst` (`references/board.cst`).
- 720p60 timing: 1280x720 active, 1650x750 total, h sync 1390–1430, v sync
  725–730, both sync polarities positive.
- The TMDS encoder is ordinary logic (the DVI 1.0 spec, §3.2). Write it fresh
  and register its output before the OSER10.

## 6. Reset and power-on

There is no reset pin. Build a POR from a counter with an initializer:

```verilog
/* verilator lint_off PROCASSINIT */
reg [16:0] por_cnt = 17'd0;
wire por = ~por_cnt[16];
always @(posedge clk) if (por) por_cnt <= por_cnt + 1'b1;
```

Yosys honours the initializer for flops. Do not rely on initial values
anywhere else: a register without one is `x` to yosys, and `opt` may fold
logic built on it.

## 7. RTL rules

- Start every file with `` `default_nettype none ``, and end it with
  `` `default_nettype wire ``.
- **BRAM inference.** Write a synchronous read into its own register, then mux
  *after* that register. A mux or reset on the read path inside the same block
  makes yosys build the RAM from LUTs or flops. Verify the mapping in the
  synth log: `DPB`/`SDPB`/`DPX9B` cells.
- Small RAMs (≤ 64 words) map to LUT RAM. That is fine, but they read
  asynchronously, so register the output when timing is tight.
- Any undriven net is an error. `build.sh` gates on yosys
  `is used but has no driver`.
- Functions called from more than one place: `function automatic`.
- No `initial` blocks except memory `$readmemh` and the POR initializer.
  `$finish` and `$display` do not exist in hardware; enforce parameter limits
  with a generate block that instantiates a nonexistent module, as
  `tinytang_link.v` does for `DIV`.
- Run `verilator --lint-only -Wall` and fix every warning, with blackboxed
  primitives (`tinytang-sim`, §6).
- **Switching a shared port between masters: drain first.** When a memory
  port moves from one client to another (a self-test to the CPU, one master
  to the next), wait until every read the old client issued has returned.
  Reads still in the controller otherwise come back to the new client, and an
  arbiter that routes returns by a tag FIFO pops tags it never pushed and
  stays out of step for good. It looks harmless until a second reader shares
  the port; then each gets the other's data (TinyExult DDR3-006). Count reads
  taken against words returned, register the count's terms, and switch only
  at zero.
- **Block RAM on a general-routed clock: launch its inputs on the falling
  edge.** This applies when a clock cannot reach the global network, such as
  the 720p pixel clock (tinytang-timing §3, hold violations). Pass every
  input of every block RAM on it through a falling-edge register: write
  enable, address and data, and read address. Instantiate `DFFN` per bit.
  Do not write `always @(negedge clk)`: Yosys can fold an enable or reset into
  it and build a rising-edge flop behind a LUT1 that inverts the clock on
  fabric routing.
  ```verilog
  module negff #(parameter integer W = 1) (input wire clk,
      input wire [W-1:0] d, output wire [W-1:0] q);
  `ifdef YOSYS
      genvar i;
      generate for (i = 0; i < W; i = i + 1) begin : b
          DFFN ff (.CLK(clk), .D(d[i]), .Q(q[i]));
      end endgenerate
  `else
      reg [W-1:0] r = {W{1'b0}};
      always @(negedge clk) r <= d;
      assign q = r;
  `endif
  endmodule
  ```
  Compute the inputs on the rising edge as before and feed them to `negff`.
  The RAM block uses only `negff`'s outputs. Behaviour is unchanged cycle for
  cycle.

  **Also mark the memory `(* no_rw_check *)`.** When a RAM is read and
  written on the same clock, Yosys emulates Verilog's read-first behaviour
  across the two ports by delaying every write one clock. It does that
  through rising-edge registers inserted right at the RAM's data, address and
  write-enable pins. Those registers come after `negff`, so they bring the
  race back. In TinyExult they were the registers that raced all along: the
  hold reports named `odd_mem.0.0_DIA_7_DFF_Q` and `pal_mem.0.0_DI_19_DFF_Q`,
  which are Yosys's, not the RTL's. `no_rw_check` says a same-address
  read/write collision may return either value, so Yosys adds nothing. Only
  use it where that is true: a line buffer never reads the half it is
  writing, and a palette read colliding with a write is one pixel of old or
  new colour.
  ```verilog
  (* no_rw_check *)
  reg [23:0] line_mem [0:2047];
  ```
  **Check the netlist, not the RTL:** every RAM data, address and enable pin
  should be driven straight by a `DFFN`, with no `DFF` in between. Each
  `DFFN`'s `CLK` should come straight from the clock net with no LUT, and the
  block-RAM cell count should be the same as before.

## 8. Flow for a new core

1. Copy the templates. Rename the top-level. Set `CORE_ID` and `CLK_HZ`.
2. Write the core and a bench per block (`tinytang-sim`). Add mutants for
   anything subtle.
3. Run `run_benches.sh benches.txt`, including a `%synth ... | -nobram` gate
   row. It must report `0 bad`.
4. Run `build.sh --synth-only` and check the cell counts and BRAM mapping
   (`tinytang-build`).
5. Run the full build, then check timing on every clock (`tinytang-timing`).
   Sweep seeds if it is close.
6. Load it (`tinytang-load`) and check the link ID reply first.

## Licensing

This repository is MIT. TinyTang firmware, nestang and several reference cores
are GPL: read them for facts (pins, frequencies, protocol bytes), but do not
paste their code into an MIT core.
