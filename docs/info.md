## How it works

This tile holds one 32-bit GF180MCU eFuse array (16 words x 2 bits, x3 select NMOS, from the
open [gf180_efuse_compiler](https://github.com/egorxe/gf180_efuse_compiler)) and a charge pump
that supplies its programming PMOS. In the stock array the programming PMOS sources sit on VDD;
here they and their n-well are a separate net, VPROG, driven by the pump. Blowing a fuse raises
its resistance from about 200 ohm, and the sense amplifier reads a blown fuse as 1.

**The experiment.** A Tiny Tapeout GF180 tile only has 3.3 V, and the stock fuses have been
blown on silicon at 4.5 V. The pump is a cross-coupled voltage doubler clocked by an on-tile
ring oscillator (about 200 MHz, trimmed with TRIM[2:0]) with pulse-skipping regulation: an
inverter-threshold comparator on VPROG/3 stops the clock above about 4.6-4.9 V (simulation).
With EN low the ring stops and a 120 um PMOS park switch ties VPROG to VDD, the same state as
the stock array. The controller can program with the pump on or off (`nopump`: EN held low,
the fuse current comes from VDD through the park switch, about 90 ohm at typical in
simulation, so a little below the stock array's 3.3 V), so each chip compares both on its own fuses.

**Nothing here is verified on silicon.** The pump on this tile is layout version v2.0: PMOS
flying capacitors, 250 um precharge diodes, a 120 um park switch, a small unloaded auxiliary
doubler that drives the gates of the NMOS switches recharging the flying capacitors, so they
keep full gate drive under load (without it, earlier versions folded back to about 3 V into a
fuse, as body effect starved those switches), and a two-phase clock that stays balanced at the
slow corner (in v1.9 one phase died there). SPICE, 450 ohm fuse-like load: at typical (3.3 V)
VPROG averages about 3.7 V and puts about 24 mW into the fuse, close to the stock array at
4.5 V (27 mW) and well above the `nopump` path (14 mW), from about 17 mA of supply current; at
the slow/hot corner (3.0 V, 125 C) about 3.3 V and 16 mW. With no load it regulates near 5 V.
So in simulation the pump is a real programming path at every corner, if a modest one.
It is safe either way: VPROG only drops under load, and the park switch holds it at VDD when
off. Program pairs with and without the pump; measuring how far VPROG really gets is the point
of the tile.

The controller (all inputs pass a 2-flop synchroniser):

- **Read** (command 01): precharges and senses all 16 words in turn and stores the 32 bits.
  `uo[5]` then shows the bit addressed by `ui[4:0]`, `uo[7]` says the readout is valid.
- **Program** (command 10): latches the bit address, trim, pulse length and mode, selects the
  word, switches the pump on, waits the fixed start-up delay (500 us) and then, unless `noready`
  or `nopump` is set, also for the pump's regulation output to report VPROG at target (time-out
  10 ms, then `err` and no pulse). It then opens the column's programming PMOS for exactly
  200 us, 1 ms, 10 ms or 100 ms (a prescaler of 10, or 100 with `fast`, gives 10 us ticks),
  closes it, switches the pump off a cycle later and reads all 32 bits back.
- **Pump only** (command 11): the same sequence with no word and no column selected: the pump
  runs for the start-up time plus the pulse time. Use it to calibrate TRIM from CLK_DIV and to
  measure the pump's own supply current.
- Changing the command while a program or pump-only sequence runs aborts it (`err`).
- Every macro control (pump EN, word select, column program lines, preset, sense) is gated
  by `ena`, `rst_n` and a 16-bit signature register that only reset loads. A TT tile is
  power-gated: selecting it powers it up with random flops and `ena` high, often with
  `rst_n` high too. A random signature matches with a chance of 1 in 65536, so the pump stays
  off and no programming PMOS opens until the first reset. The column lines are also gated
  with the pulse state and the pump EN with the start, pulse and hold states.
- **Hold `rst_n` low before selecting the project** and release it only after the clock runs;
  the project does nothing useful until it has been reset once.

### Pinout

| Pin | Name | Meaning |
|---|---|---|
| ui[4:0] | bit | bit address 0-31 (word = bit[4:1], column = bit[0]); also selects the readout bit |
| ui[5] | go | rising edge runs the command; after reset go must be low once before a command is accepted |
| ui[7:6] | cmd | 01 read all, 10 program, 11 pump only, 00 nothing |
| uio[2:0] | trim | pump ring trim, 0 fastest, 7 slowest (latched at go) |
| uio[4:3] | pulse | 0 = 200 us, 1 = 1 ms, 2 = 10 ms, 3 = 100 ms (latched at go) |
| uio[5] | nopump | 1 = keep the pump off, program from VDD through the park switch |
| uio[6] | noready | 1 = do not wait for the pump's regulation output, start-up delay only |
| uio[7] | fast | 1 = the clock is 10 MHz (times stay the same) |
| uo[0] | clk_div | pump ring clock divided by 64 (about 3 MHz when trimmed), straight from the pump |
| uo[1] | pump_en | pump EN as driven |
| uo[2] | vprog_ok | the pump's regulation output, synchronised |
| uo[3] | pulse | pulse window (fuse current on; in pump-only mode the same window) |
| uo[4] | busy | a command is running |
| uo[5] | rd | bit `ui[4:0]` of the last readout |
| uo[6] | err | the last program or pump-only run was aborted or timed out |
| uo[7] | valid | the readout is complete |
| ua[0] | vmon | VPROG / 3 (analog, monitor only) |

All uio pins are inputs. The project clock is 1 MHz (`fast` = 0) or 10 MHz (`fast` = 1).

## How to test

Use `test/demoboard/pump_efuse.py` on the demo board (MicroPython, tt-micropython-firmware).
`start()` calls `tt.reset_project(True)` before `enable()` (and again after it, since `enable()`
may toggle reset on the first load), starts the clock and only then releases reset. Do the same
by hand: `tt.reset_project(True)`, then `tt.shuttle.tt_um_pcider_pump_efuse.enable()`. It
checks every `enable()` return value, logs every action to `pump_efuse_log.csv` on the board
and refuses a second attempt on a bit at the same mode, trim and pulse unless `force=True`.

```
mpremote rtc --set + cp test/demoboard/pump_efuse.py : + repl
>>> import pump_efuse as pe
>>> pe.start('chip01')
>>> pe.read_all()
>>> pe.pump_only('100ms', trim=3)
>>> pe.program(0, '200us', trim=3)
>>> pe.program(1, '200us', pump=False)
```

### Programming procedure

1. Read all 32 bits (`read_all()`); a fresh chip reads all 0.
2. Calibrate TRIM: for trim 0 to 7 run `pump_only('100ms', trim=t)` and measure `uo[0]` with a
   scope or frequency counter while `uo[3]` is high. Pick the code closest to 3.1 MHz on
   `uo[0]` (200 MHz ring divided by 64; 2.6-3.6 MHz is fine), or the fastest code (0) if none
   gets there. Simulation with layout parasitics puts the ring well below its design frequency
   (about 114 MHz at code 3 at typical, under 2 MHz on `uo[0]`), so expect code 0 at typical
   and slow corners. Note `err`: if the regulation output never reports the target, use `wait_ready=False` from then on.
3. Program pairs: the even bit of a word with the pump, the odd bit with the pump bypassed,
   same pulse, so both modes see the same word and sense amplifier. Start with 200 us (the
   pump was meant for 100-350 us at about 12 mA, which simulation now doubts).
4. A bit that still reads 0: do not repeat the same setting. Step to a longer pulse (1 ms,
   10 ms, 100 ms), then to another trim (more pump current under load), on a new bit if
   you want a clean comparison.
5. Copy the log off the board (`mpremote cp :pump_efuse_log.csv .`).

### Bench notes

- **VPROG monitor.** `ua[0]` carries VPROG / 3 from a divider of three 20 kohm poly
  resistors (about 60 kohm) between VPROG and ground, so VPROG = 3 x `ua[0]`. Read it with a
  high-impedance meter or a 10x scope probe: the divider's output impedance is about 13 kohm,
  so a 1 Mohm load reads about 1% low and anything heavier pulls it down. The divider draws
  about 55 uA at 3.3 V and 80 uA at 5 V from VPROG, a small part of the fuse current. With the
  pump off, `ua[0]` reads about VDD / 3 (the park switch holds VPROG at VDD). During a
  program pulse it shows how far VPROG sags under the fuse; `pump_only` shows the unloaded
  regulation level. `ua[0]` is a monitor only, nothing on the tile drives it otherwise.
- Measure the 3.3 V supply current with a shunt (for example 1 ohm in the tile supply, or
  the demo board's current sense if fitted) on a scope, triggered on `uo[3]`. A fuse that
  blows shows a current step down during the pulse; this tells you when it opened, which the
  readout cannot. Simulation expects about 20 mA from the supply while pumping into a fuse;
  record the pump alone (`pump_only`) as the baseline for each trim.
- The literature reports that retrying a fuse at the same voltage does not help. Change the
  setting instead of retrying, and log any partly blown fuse (a current step but readout 0)
  as a result.
- Keep pulses short: 100 ms pulses with the pump are a stress test of the pump and wiring.
- `clk_div` is taken from the ring before the pulse-skip gate, so it runs whenever the pump is
  enabled, also while regulation skips cycles; measure it any time `uo[1]` is high.

## External hardware

A current shunt and scope (or a current probe) on the 3.3 V supply, a frequency counter or
scope on `uo[0]`, and a high-impedance meter or scope probe on `ua[0]` for VPROG. None of
them is needed to read or program.

## Credits

The eFuse array is generated by [gf180_efuse_compiler](https://github.com/egorxe/gf180_efuse_compiler)
by egorxe, Apache-2.0, with the programming PMOS sources split onto a VPROG pin and cells
renamed with the prefix `pcider_pump_`.

The divider monitor on `ua[0]` follows the idea of barakhoffer's chargepump27 Tiny Tapeout
project, which brings its pump output out through a divider in the same way.
