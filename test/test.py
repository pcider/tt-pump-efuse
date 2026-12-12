# SPDX-FileCopyrightText: © 2026 cider
# SPDX-License-Identifier: Apache-2.0

import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer

READ, PROG, DRY = 1, 2, 3
PULSE_US = (200, 1000, 10000, 100000)
STARTUP_US = 500
READY_TIMEOUT_US = 10000
GL = os.environ.get('GATES') == 'yes'


def ui(addr=0, go=0, cmd=0):
    return addr | go << 5 | cmd << 6


def uio(trim=0, pulse=0, nopump=0, noready=0, fast=0):
    return trim | pulse << 3 | nopump << 5 | noready << 6 | fast << 7


def uo_bit(dut, n):
    return int(str(dut.uo_out.value)[7 - n] == '1')


def val(sig):
    v = sig.value
    return int(v) if v.is_resolvable else None


class Watch:
    # samples both macros mid-cycle: a COL_PROG_N bit is low only with a one-hot word
    # select set up before the pulse and held through it, one fuse at a time, and the pump
    # EN is only high while the controller is busy and out of reset. Records every pulse
    # as (word, col, cycles, EN high all through, VPROG_OK high at the start) and every
    # EN-high stretch as (cycles, cycles from EN to the first pulse cycle or None)
    def __init__(self, dut):
        self.dut = dut
        self.pulses = []
        self.en_runs = []
        self.clk_div_edges = 0
        cocotb.start_soon(self.run())

    async def run(self):
        u = self.dut.user_project
        f, p = u.u_efuse, u.u_pump
        prev_sel = 0
        run = None
        en_run = None
        last_div = 0
        while True:
            await FallingEdge(self.dut.clk)
            cpn, sel, en, ok = val(f.COL_PROG_N), val(f.BIT_SEL), val(p.EN), val(p.VPROG_OK)
            if None in (cpn, sel, en):
                continue
            div = uo_bit(self.dut, 0)
            if div != last_div:
                self.clk_div_edges += 1
                last_div = div
            if en:
                assert uo_bit(self.dut, 4), 'pump EN high while the controller is idle'
                assert self.dut.rst_n.value == 1, 'pump EN high in reset'
                if en_run is None:
                    en_run = [0, None]
                en_run[0] += 1
            elif en_run is not None:
                self.en_runs.append(tuple(en_run))
                en_run = None
            low = [c for c in range(2) if not cpn >> c & 1]
            assert len(low) <= 1, f'both columns programmed at once: {cpn:02b}'
            if low:
                assert sel and sel & (sel - 1) == 0, f'BIT_SEL {sel:016b} not one-hot during a pulse'
                assert sel == prev_sel, 'BIT_SEL changed during a pulse or was not set up a cycle before'
                word = sel.bit_length() - 1
                if run is None:
                    run = [word, low[0], 0, True, ok == 1]
                    if en_run is not None and en_run[1] is None:
                        en_run[1] = en_run[0]
                assert run[:2] == [word, low[0]], f'pulse moved from {run[:2]} to {[word, low[0]]}'
                run[2] += 1
                run[3] = run[3] and en == 1
            elif run is not None:
                self.pulses.append(tuple(run))
                run = None
            prev_sel = sel


async def setup(dut, mhz=1):
    clock = Clock(dut.clk, 1000 // mhz, unit='ns')
    cocotb.start_soon(clock.start())
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    dut.user_project.u_pump.never_ready.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)
    return Watch(dut)


async def start(dut, cmd, addr=0, **cfg):
    dut.uio_in.value = uio(**cfg)
    dut.ui_in.value = ui(addr, cmd=cmd)
    await ClockCycles(dut.clk, 3)
    dut.ui_in.value = ui(addr, go=1, cmd=cmd)


async def finish(dut, addr=0, limit=2000000):
    n = 0
    while uo_bit(dut, 4):
        await ClockCycles(dut.clk, 1)
        n += 1
        assert n < limit, 'command did not finish'
    dut.ui_in.value = ui(addr)
    await ClockCycles(dut.clk, 4)
    return n


async def command(dut, cmd, addr=0, **cfg):
    await start(dut, cmd, addr, **cfg)
    await ClockCycles(dut.clk, 4)
    assert uo_bit(dut, 4), 'busy did not rise'
    return 4 + await finish(dut, addr)


async def read_all(dut):
    await command(dut, READ)
    assert uo_bit(dut, 7), 'readout not valid'
    bits = 0
    for b in range(32):
        dut.ui_in.value = ui(b)
        await ClockCycles(dut.clk, 3)
        bits |= uo_bit(dut, 5) << b
    dut.ui_in.value = 0
    await ClockCycles(dut.clk, 2)
    return bits


async def program(dut, bit, pulse=0, **cfg):
    await command(dut, PROG, bit, pulse=pulse, **cfg)
    assert uo_bit(dut, 7), 'no readout after programming'
    dut.ui_in.value = ui(bit)
    await ClockCycles(dut.clk, 3)
    return uo_bit(dut, 5)


@cocotb.test()
async def test_blank_reads_zero(dut):
    w = await setup(dut)
    assert not uo_bit(dut, 7), 'readout valid after reset'
    assert await read_all(dut) == 0
    assert w.en_runs == [] and w.pulses == [], 'pump or fuse touched by a read'


@cocotb.test()
async def test_program_with_pump(dut):
    w = await setup(dut)
    before = await read_all(dut)
    random.seed(200)
    bits = random.sample(range(32), 6)
    for b in bits:
        n0 = len(w.pulses)
        assert await program(dut, b, trim=b & 7) == 1, f'bit {b} not programmed'
        assert w.pulses[n0:] == [(b >> 1, b & 1, 200, True, True)], f'bit {b}: {w.pulses[n0:]}'
        cycles, lead = w.en_runs[-1]
        assert lead >= STARTUP_US, f'pulse started {lead} us after EN'
        assert cycles <= lead + 200 + 4, f'EN stayed on {cycles} us'
        assert not uo_bit(dut, 6)
    want = before
    for b in bits:
        want |= 1 << b
    assert await read_all(dut) == want


@cocotb.test()
async def test_pulse_lengths(dut):
    w = await setup(dut)
    for pulse, us in enumerate(PULSE_US):
        await program(dut, 30 + (pulse & 1), pulse=pulse, noready=1)
        assert w.pulses[-1][2] == us, f'pulse {pulse}: {w.pulses[-1]}, want {us} cycles'


@cocotb.test()
async def test_fast_clock(dut):
    w = await setup(dut, mhz=10)
    await program(dut, 29, pulse=1, fast=1)
    assert w.pulses[-1][:3] == (14, 1, 10000), f'{w.pulses[-1]}'
    assert w.en_runs[-1][1] >= STARTUP_US * 10


@cocotb.test()
async def test_bypass_no_pump(dut):
    w = await setup(dut)
    assert await program(dut, 7, nopump=1) == 1
    assert w.pulses[-1][:3] == (3, 1, 200)
    assert w.en_runs == [], 'pump EN rose in bypass mode'
    assert w.clk_div_edges == 0


@cocotb.test()
async def test_pump_only(dut):
    w = await setup(dut)
    before = await read_all(dut)
    n0 = len(w.pulses)
    await command(dut, DRY, 12, pulse=1, trim=5)
    assert len(w.pulses) == n0, 'pump-only run blew a fuse'
    assert len(w.en_runs) == 1 and w.en_runs[0][0] >= STARTUP_US + 1000
    assert w.clk_div_edges > 400, f'CLK_DIV toggled {w.clk_div_edges} times'
    assert uo_bit(dut, 7) and not uo_bit(dut, 6)
    assert await read_all(dut) == before


@cocotb.test()
async def test_waits_for_ready(dut):
    w = await setup(dut)
    p = dut.user_project.u_pump
    p.never_ready.value = 1
    await start(dut, PROG, 20)
    await ClockCycles(dut.clk, 900)
    assert uo_bit(dut, 1) and not uo_bit(dut, 3), 'pulse started without VPROG_OK'
    p.never_ready.value = 0
    await ClockCycles(dut.clk, 20)
    assert uo_bit(dut, 3), 'pulse did not start after VPROG_OK'
    await finish(dut)
    assert w.pulses[-1] == (10, 0, 200, True, True)
    assert w.en_runs[-1][1] >= 900


@cocotb.test()
async def test_ready_timeout(dut):
    w = await setup(dut)
    before = await read_all(dut)
    dut.user_project.u_pump.never_ready.value = 1
    n = await command(dut, PROG, 21)
    assert uo_bit(dut, 6), 'no error after a ready timeout'
    assert not uo_bit(dut, 1)
    assert w.pulses == [] and len(w.en_runs) == 1
    total = STARTUP_US + READY_TIMEOUT_US
    assert total <= n <= total + 200, f'timeout after {n} cycles'
    assert await read_all(dut) == before
    n0 = len(w.pulses)
    assert await program(dut, 21, noready=1) == 1
    assert w.pulses[n0:] == [(10, 1, 200, True, False)]
    assert not uo_bit(dut, 6)
    dut.user_project.u_pump.never_ready.value = 0


@cocotb.test()
async def test_abort_on_command_change(dut):
    w = await setup(dut)
    for when in (300, 700):
        await start(dut, PROG, 16, pulse=2)
        await ClockCycles(dut.clk, when)
        dut.ui_in.value = ui(16, go=1, cmd=READ)
        await ClockCycles(dut.clk, 8)
        assert not uo_bit(dut, 1) and not uo_bit(dut, 3), 'abort did not stop the pump and pulse'
        await finish(dut)
        assert uo_bit(dut, 6), 'abort not flagged'
        dut.ui_in.value = 0
        await ClockCycles(dut.clk, 4)
    assert len(w.pulses) == 1 and w.pulses[0][:2] == (8, 0) and w.pulses[0][2] < 210, f'{w.pulses}'


@cocotb.test()
async def test_reset_and_ena_force_off(dut):
    w = await setup(dut)
    u = dut.user_project
    # reset during the pump startup: EN off at once
    await start(dut, PROG, 5, pulse=3)
    await ClockCycles(dut.clk, 300)
    assert uo_bit(dut, 1) and not uo_bit(dut, 3)
    dut.rst_n.value = 0
    await Timer(50, unit='ns')
    assert val(u.u_pump.EN) == 0, 'EN not forced off by reset'
    assert val(u.u_efuse.BIT_SEL) == 0 and val(u.u_efuse.COL_PROG_N) == 3
    dut.ui_in.value = 0
    await ClockCycles(dut.clk, 2)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)
    assert not uo_bit(dut, 1) and not uo_bit(dut, 4)
    # ena low during a pulse: EN off and the column released at once, then reset
    await start(dut, PROG, 5, pulse=3)
    await ClockCycles(dut.clk, 600)
    assert uo_bit(dut, 1) and uo_bit(dut, 3)
    dut.ena.value = 0
    await Timer(50, unit='ns')
    assert val(u.u_pump.EN) == 0, 'EN not forced off by ena'
    assert val(u.u_efuse.COL_PROG_N) == 3, 'COL_PROG_N not released by ena'
    await ClockCycles(dut.clk, 2)
    dut.ui_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 2)
    assert val(u.u_efuse.BIT_SEL) == 0
    assert val(u.u_efuse.PRESET_N) == 1 and val(u.u_efuse.SENSE) == 0
    dut.ena.value = 1
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)
    assert not uo_bit(dut, 1) and not uo_bit(dut, 4)
    assert all(c < 700 for c, _ in w.en_runs)


@cocotb.test()
async def test_held_command_at_reset(dut):
    # a program or pump-only command already on ui_in, with go held high through reset
    # release, must not run: no pulse, no word select, pump EN low, until go has been low
    w = await setup(dut)
    u = dut.user_project
    sel_seen = []

    async def sel_watch():
        while True:
            await FallingEdge(dut.clk)
            if val(u.u_efuse.BIT_SEL):
                sel_seen.append(val(u.u_efuse.BIT_SEL))

    patterns = [(0xA2, 0), (0xA2, uio(noready=1)), (0xA2, uio(nopump=1)),
                (ui(31, go=1, cmd=PROG), uio(pulse=3, noready=1)),
                (ui(0, go=1, cmd=PROG), uio(fast=1)), (ui(12, go=1, cmd=DRY), uio(noready=1)),
                (0xFF, 0xFF)]
    for ui_v, uio_v in patterns:
        dut.rst_n.value = 0
        dut.ui_in.value = ui_v
        dut.uio_in.value = uio_v
        await ClockCycles(dut.clk, 5)
        watcher = cocotb.start_soon(sel_watch())
        dut.rst_n.value = 1
        await ClockCycles(dut.clk, STARTUP_US + 1500)
        watcher.cancel()
        assert w.pulses == [], f'ui_in {ui_v:02x}: held command pulsed {w.pulses}'
        assert w.en_runs == [] and not uo_bit(dut, 1), f'ui_in {ui_v:02x}: pump EN rose'
        assert sel_seen == [], f'ui_in {ui_v:02x}: BIT_SEL driven {sel_seen[:4]}'
        assert not uo_bit(dut, 4) and not uo_bit(dut, 3), f'ui_in {ui_v:02x}: command started'
    # go released, then a fresh edge runs normally
    dut.ui_in.value = ui(2, cmd=PROG)
    dut.uio_in.value = 0
    await ClockCycles(dut.clk, 4)
    before = await read_all(dut)
    assert await program(dut, 2, noready=1) == 1
    assert w.pulses[-1][:3] == (1, 0, 200)
    assert await read_all(dut) == before | 1 << 2


SIG = 0xA5C3
# sig first, and settled before the rest: a random signature turns the gates off
FLOPS = ['sig', 'ui_m', 'ui_s', 'uio_m', 'uio_s', 'rdy_m', 'rdy_s', 'rdy_seen', 'go_q', 'arm_cnt', 'armed',
         'state', 'cmd_l', 'col_l', 'psel_l', 'nopump_l', 'noready_l', 'fast_l', 'trim_l', 'pre', 'cnt',
         'word', 'step', 'bit_sel', 'col_q', 'en_q', 'preset_n_q', 'sense_q', 'shadow', 'valid', 'err']


@cocotb.test(skip=GL)
async def test_random_power_up(dut):
    # a TT tile powers up with random flops and ena high, and rst_n is often high too:
    # over 256 random power-ups (clock stopped, then running) nothing may reach the macros
    # before the first reset
    u = dut.user_project
    f, p = u.u_efuse, u.u_pump
    clock = Clock(dut.clk, 1, unit='us')
    rng = random.Random(2612)

    def quiet(why):
        assert val(p.EN) == 0, f'{why}: pump EN {p.EN.value}'
        assert val(f.BIT_SEL) == 0, f'{why}: BIT_SEL {f.BIT_SEL.value}'
        assert val(f.COL_PROG_N) == 3, f'{why}: COL_PROG_N {f.COL_PROG_N.value}'
        assert val(f.PRESET_N) == 1 and val(f.SENSE) == 0, f'{why}: preset/sense driven'

    for seed in range(256):
        dut.ena.value = 1
        dut.rst_n.value = 1
        dut.ui_in.value = rng.choice([0, 0xA2, 0xE2, rng.randrange(256)])
        dut.uio_in.value = rng.randrange(256)
        for name in FLOPS:
            h = u.u_sig.r if name == 'sig' else getattr(u, name)
            v = rng.randrange(1 << len(h))
            while name == 'sig' and v == SIG:
                v = rng.randrange(1 << 16)
            h.value = v
            if name == 'sig':
                await Timer(1, unit='ns')
        await Timer(200, unit='ns')
        quiet(f'seed {seed}, no clock')
        clock.start()
        for c in range(rng.choice([50, 600, 2000])):
            await FallingEdge(dut.clk)
            quiet(f'seed {seed}, clock cycle {c}')
        clock.stop()
        await Timer(1, unit='us')
    # the first reset makes the tile usable
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await Timer(5, unit='us')
    dut.rst_n.value = 1
    clock.start()
    await ClockCycles(dut.clk, 4)
    w = Watch(dut)
    before = await read_all(dut)
    assert await program(dut, 9, noready=1) == 1
    assert w.pulses[-1][:3] == (4, 1, 200)
    assert await read_all(dut) == before | 1 << 9
    clock.stop()


@cocotb.test()
async def test_demoboard_script(dut):
    # runs test/demoboard/pump_efuse.py, the demo board script, against the design through a
    # stand-in ttboard module, in real time at 1 MHz
    import sys
    import tempfile
    import time
    from cocotb.task import bridge, resume
    from cocotb.utils import get_sim_time
    here = os.path.dirname(os.path.abspath(__file__))
    sys.path[:0] = [os.path.join(here, 'mpy'), os.path.join(here, 'demoboard')]
    from ttboard import demoboard
    import pump_efuse as pe
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 1
    u = dut.user_project
    u.u_pump.never_ready.value = 0
    for i in range(16):
        u.u_efuse.fuses[i].value = 0
    w = Watch(dut)
    enables = []

    async def put(sig, v):
        sig.value = v
        await Timer(500, unit='ns')

    async def clock(hz):
        cocotb.start_soon(Clock(dut.clk, 10 ** 9 // hz, unit='ns').start())
        await Timer(1, unit='us')

    async def reset(v):
        dut.rst_n.value = 0 if v else 1
        await Timer(1, unit='us')

    async def out():
        await Timer(300, unit='ns')
        return int(dut.uo_out.value)

    async def sleep(ns):
        await Timer(ns, unit='ns')

    async def now_us():
        return int(get_sim_time('us'))

    def enable(name):
        enables.append(name)
        return len(enables) > 1

    demoboard.HOOKS.update(
        ui=resume(lambda v: put(dut.ui_in, v)), uio=resume(lambda v: put(dut.uio_in, v)),
        uo=resume(out), clock=resume(clock), reset=resume(reset), oe=lambda v: None, enable=enable)
    time.sleep_us = resume(lambda n: sleep(n * 1000))
    time.sleep_ms = resume(lambda n: sleep(n * 1000000))
    time.ticks_us = resume(now_us)
    time.ticks_diff = lambda a, b: a - b
    tmp = tempfile.mkdtemp()
    cwd = os.getcwd()
    os.chdir(tmp)

    def session():
        try:
            pe.start('sim')
            raise AssertionError('a failed enable() was not caught')
        except RuntimeError as e:
            assert 'enable()' in str(e)
        pe.start('sim')
        assert pe.read_all() == '0' * 32
        assert pe.pump_only('200us', trim=5)
        assert pe.program(3, '200us', trim=2, confirm=False) == 1
        assert pe.program(4, '1ms', pump=False, confirm=False) == 1
        assert pe.program(4, '1ms', confirm=False) == 1
        assert pe.read_all() == '000110' + '0' * 26

    try:
        await bridge(session)()
    finally:
        os.chdir(cwd)
    lines = open(os.path.join(tmp, pe.LOG)).read().split('\n')
    assert lines[0] == pe.HEADER
    rows = [dict(zip(pe.HEADER.split(','), r.split(','))) for r in lines[1:] if r]
    assert [r['action'] for r in rows] == ['read_all', 'pump_only', 'program', 'program', 'read_all']
    p1, p2 = rows[2], rows[3]
    assert (p1['bit'], p1['mode'], p1['trim'], p1['err'], p1['saw_en'], p1['before'], p1['after']) == ('3', 'pump', '2', '0', '1', '0', '1'), p1
    assert (p2['bit'], p2['mode'], p2['err'], p2['saw_en'], p2['after']) == ('4', 'nopump', '0', '0', '1'), p2
    assert rows[1]['saw_en'] == '1' and rows[1]['err'] == '0'
    assert w.pulses == [(1, 1, 200, True, True), (2, 0, 1000, False, False)], w.pulses
    assert enables == [pe.PROJECT, pe.PROJECT]
