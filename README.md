# tinytang-skills

Agent skills for building FPGA cores for **TinyTang** on the Sipeed
**Tang Console 138K** (Gowin GW5AST-138) with a fully open toolchain:
yosys, nextpnr-himbaechel and apicula, using the GW5AST forks.

The skills are written so that a smaller model can follow them step by step.
Every script either prints `OK` or refuses with the reason. Every rule comes
from a real failure on this board.

## Install

```bash
npx skills add aquasock/tinytang-skills          # all five
npx skills add aquasock/tinytang-skills@tinytang-build
```

Or copy `skills/<name>/` into your agent's skills directory.

## Skills

| Skill | Use it for |
|---|---|
| [tinytang-hdl](skills/tinytang-hdl/SKILL.md) | Writing the RTL: board pins, the TinyTang link UART (template core + demo), PLLs, HDMI/DVI, POR, BRAM inference |
| [tinytang-build](skills/tinytang-build/SKILL.md) | Toolchain setup, synthesis → PnR → bitstream with safety gates, `.cst`/`.sdc`, errors seen in practice |
| [tinytang-timing](skills/tinytang-timing/SKILL.md) | Reading nextpnr timing, critical-path breakdown, seed sweeps and census |
| [tinytang-sim](skills/tinytang-sim/SKILL.md) | Icarus benches, mutation tests, gate-level sim of the yosys netlist, Verilator lint |
| [tinytang-load](skills/tinytang-load/SKILL.md) | Loading bitstreams onto the board (one-wire and two-wire paths) |

## Requirements

- [oss-cad-suite](https://github.com/YosysHQ/oss-cad-suite-build): yosys,
  iverilog, verilator, openFPGALoader and python.
- The GW5AST forks [aquasock/apicula](https://github.com/aquasock/apicula) and
  [aquasock/nextpnr](https://github.com/aquasock/nextpnr) (branch `epic/gw5ast138c`).
  The device database is generated once, from a Gowin IDE 1.9.11.03 install.
- Strongly recommended: the patched chipdb (`tinytang-build/scripts/nextpnr_arcs.patch`).
  Without it, LUT1–3 have no timing arcs and Fmax is badly overstated.
- `pyserial`, for loading over the console's UART.

`skills/tinytang-build/scripts/check_toolchain.sh` checks the build toolchain.
`tinytang-build` §1 explains how to install them.

## Quick start

```bash
S=skills
bash $S/tinytang-build/scripts/check_toolchain.sh
bash $S/tinytang-sim/scripts/run_benches.sh $S/tinytang-hdl/templates/benches.txt
cd $S/tinytang-hdl/templates
bash ../../tinytang-build/scripts/build.sh -t link_demo_top -c link_demo.cst -s link_demo.sdc \
    -o build link_demo_top.v tinytang_link.v
```

## Status

| Item | Status |
|---|---|
| build, timing, sim scripts | Used on real designs (TinyVCMI DDR3 controller) |
| one-wire load | Tested on hardware |
| two-wire load paths | Untested |
| `tinytang_link.v`, `link_demo_top.v` | RTL sim, gate sim and mutants pass; **not yet run on hardware** |

## License

MIT. See [LICENSE](LICENSE). The TinyTang firmware and some reference cores
are GPL; these skills only reference facts from them (pins, frequencies,
protocol bytes) and contain no code from them.
