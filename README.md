![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg)

# Charge-pumped eFuse (Tiny Tapeout GF180, 1x2)

A 32-bit GF180MCU eFuse array (16 x 2, x3 select NMOS, from
[gf180_efuse_compiler](https://github.com/egorxe/gf180_efuse_compiler)) whose programming PMOS
runs from an on-tile charge pump (VPROG, meant to reach about 4.8 V from 3.3 V) instead of the
3.3 V rail. Every chip can also program with the pump off, for comparison.

**Nothing here is verified on silicon.** The pump (v2.0) is SPICE-simulated only. Into a
fuse-like load it gives about 3.7 V at typical and 3.3 V at the slow/hot corner, about the fuse
power of the stock array at 4.5 V at typical, so program pairs with and without the pump.

- `ua[0]` is VPROG / 3 (a 60 kohm divider): measure VPROG as 3 x `ua[0]` with a high-impedance meter.
- Datasheet, pinout, programming procedure and bench notes: [docs/info.md](docs/info.md)
- Demo board script (MicroPython): [test/demoboard/pump_efuse.py](test/demoboard/pump_efuse.py)

## How this repository is submitted

This is a custom GDS submission. The `gds` workflow does not run LibreLane; it packages the
committed layout with `TinyTapeout/tt-gds-action/custom_gds` and runs the normal precheck.
It uses the analog 1x2 template (one analog pin, `ua[0]` = VPROG / 3). The layout needs three
hard macros (`macros/`: the pump, the fuse array and the VPROG / 3 divider) and a custom PDN
script (`src/pdn_cfg.tcl`: one VPWR/VGND strap over every macro power port, the VPROG wire,
a 20 um wide Metal3 bar between the pump and the fuse array with a spine to the divider, and
the Metal4 line from the divider to `ua[0]`; VPROG has no tile pin of its own), so it is hardened locally
and the exact final files are committed in `gds/`, `lef/` and `gl/`.

`src/` stays as the source of the layout; it is not rebuilt by CI.

## Checks

- RTL test (`cd test && make -B`): behavioural models of both macros, including a run of the
  demo board script against the design.
- Gate-level test on the committed netlist:

  ```sh
  cd test
  cp ../gl/tt_um_pcider_pump_efuse.v gate_level_netlist.v
  make -B GATES=yes PDK_ROOT=<gf180mcu PDK root>
  ```
