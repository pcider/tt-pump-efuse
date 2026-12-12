# SPDX-FileCopyrightText: © 2026 cider
# SPDX-License-Identifier: Apache-2.0
#
# Charge-pumped eFuse test for the Tiny Tapeout demo board (RP2040 or RP2350 with
# tt-micropython-firmware). Copy it to the board and use it from the REPL:
#
#   mpremote rtc --set + cp test/demoboard/pump_efuse.py : + repl
#   >>> import pump_efuse as pe
#   >>> pe.start('chip01')              # select the project, 1 MHz clock, reset
#   >>> pe.read_all()                   # 32 bits
#   >>> pe.pump_only('100ms', trim=3)   # pump on, no fuse: measure CLK_DIV on uo[0] and the supply current
#   >>> pe.program(4, '200us', trim=3)  # blow bit 4 with the pump, asks first
#   >>> pe.program(5, '200us', pump=False)  # bit 5 from 3.3 V only (pump bypassed)
#
# Every enable() return value is checked. Every read_all, pump_only and program attempt
# appends one row to pump_efuse_log.csv on the board and prints it. A second attempt on
# a bit with the same mode, trim and pulse is refused unless force=True: a fuse that
# did not open at one setting is not expected to open on a retry at the same setting.

import time
from ttboard.demoboard import DemoBoard
from ttboard.mode import RPMode

PROJECT = 'tt_um_pcider_pump_efuse'
LOG = 'pump_efuse_log.csv'
HEADER = 'timestamp,chip_id,action,bit,mode,trim,pulse,attempt,err,saw_en,saw_ready,busy_us,before,after'
READ, PROG, DRY = 1, 2, 3
PULSES = {'200us': (0, 200), '1ms': (1, 1000), '10ms': (2, 10000), '100ms': (3, 100000)}
STARTUP_US = 500
TIMEOUT_US = 10000

tt = None
chip_id = ''
clock_hz = 1000000


def ui(addr=0, go=0, cmd=0):
    return addr | go << 5 | cmd << 6


def uio(trim=0, pulse=0, nopump=0, noready=0, fast=0):
    return trim | pulse << 3 | nopump << 5 | noready << 6 | fast << 7


def put(ui_val, uio_val=None):
    if uio_val is not None:
        tt.uio_in.value = uio_val
    tt.ui_in.value = ui_val
    time.sleep_us(20)


def uo():
    return int(tt.uo_out.value)


def bit_of(v, n):
    return v >> n & 1


def enable_project():
    proj = getattr(tt.shuttle, PROJECT)
    ok = proj.enable()
    if ok is False or ok is None and getattr(tt.shuttle, 'enabled', None) is None:
        raise RuntimeError('enable() of %s failed (returned %r)' % (PROJECT, ok))
    on = getattr(tt.shuttle, 'enabled', None)
    if on is not None and getattr(on, 'name', PROJECT) != PROJECT:
        raise RuntimeError('enable() returned %r but %s is selected' % (ok, on.name))
    return ok


def start(chip, hz=1000000):
    global tt, chip_id, clock_hz
    tt = DemoBoard.get()
    tt.mode = RPMode.ASIC_RP_CONTROL
    # hold rst_n low while the tile powers up: a TT tile powers up with random flops and
    # ena high, and only reset loads the signature that lets anything reach the fuses.
    # enable() may toggle reset on the first load, so assert it again afterwards
    tt.reset_project(True)
    enable_project()
    tt.reset_project(True)
    tt.uio_oe_pico.value = 0xff
    tt.ui_in.value = 0
    tt.uio_in.value = 0
    tt.clock_project_PWM(hz)
    time.sleep_ms(1)
    tt.reset_project(False)
    time.sleep_ms(1)
    chip_id = chip
    clock_hz = hz
    print('chip %s, %s selected, %d Hz clock, reset done' % (chip, PROJECT, hz))


def reset():
    tt.ui_in.value = 0
    tt.reset_project(True)
    time.sleep_ms(1)
    tt.reset_project(False)
    time.sleep_ms(1)


def need_start():
    if tt is None:
        raise RuntimeError('call start(chip_id) first')


def stamp():
    return '%04d-%02d-%02dT%02d:%02d:%02d' % time.localtime()[:6]


def log(action, bit='', mode='', trim='', pulse='', attempt='', err='', saw_en='', saw_ready='', busy_us='',
        before='', after=''):
    try:
        open(LOG).close()
    except OSError:
        with open(LOG, 'w') as f:
            f.write(HEADER + '\n')
    row = ','.join(str(x) for x in (stamp(), chip_id, action, bit, mode, trim, pulse, attempt, err, saw_en,
                                    saw_ready, busy_us, before, after))
    with open(LOG, 'a') as f:
        f.write(row + '\n')
    print(row)


def tried(bit, mode, trim, pulse):
    n = 0
    same = 0
    try:
        with open(LOG) as f:
            for line in f:
                c = line.strip().split(',')
                if len(c) > 7 and c[1] == chip_id and c[2] == 'program' and c[3] == str(bit):
                    n += 1
                    if c[4] == mode and c[5] == str(trim) and c[6] == pulse:
                        same += 1
    except OSError:
        pass
    return n, same


def run(cmd, addr=0, cfg=0, limit_us=20000):
    # start a command, poll busy until it ends; returns (uo at the end, saw EN, saw ready, busy us)
    put(ui(addr, cmd=cmd), cfg)
    put(ui(addr, go=1, cmd=cmd))
    saw_en = saw_ready = 0
    t0 = time.ticks_us()
    while True:
        v = uo()
        saw_en |= bit_of(v, 1)
        saw_ready |= bit_of(v, 2)
        if not bit_of(v, 4):
            break
        if time.ticks_diff(time.ticks_us(), t0) > limit_us:
            put(0)
            reset()
            raise RuntimeError('command %d still busy after %d us; aborted and reset' % (cmd, limit_us))
    busy = time.ticks_diff(time.ticks_us(), t0)
    put(ui(addr))
    return uo(), saw_en, saw_ready, busy


def read_bits():
    v = run(READ)[0]
    if not bit_of(v, 7):
        raise RuntimeError('readout not valid (uo[7] low)')
    bits = 0
    for b in range(32):
        put(ui(b))
        bits |= bit_of(uo(), 5) << b
    put(0)
    return bits


def show(bits):
    return ''.join(str(bits >> b & 1) for b in range(32))


def read_all():
    need_start()
    bits = read_bits()
    s = show(bits)
    for w in range(16):
        print('  word %2d  bits %d %d' % (w, bits >> (2 * w + 1) & 1, bits >> (2 * w) & 1))
    print('bits 0..31: %s  (%d of 32 read 1)' % (s, s.count('1')))
    log('read_all', after=s)
    return s


def pulse_cfg(pulse):
    if pulse not in PULSES:
        raise ValueError('pulse must be one of %s' % ', '.join(PULSES))
    return PULSES[pulse]


def check_trim(trim):
    if not 0 <= trim <= 7:
        raise ValueError('trim must be 0 to 7')


def pump_only(pulse='100ms', trim=3, wait_ready=True):
    # the full programming sequence with no fuse selected: measure CLK_DIV on uo[0] and
    # the supply current (shunt) while uo[3] is high
    need_start()
    check_trim(trim)
    code, us = pulse_cfg(pulse)
    limit = STARTUP_US + TIMEOUT_US + us + 20000
    v, saw_en, saw_ready, busy = run(DRY, 0, uio(trim, code, 0, 0 if wait_ready else 1), limit)
    err = bit_of(v, 6)
    log('pump_only', '', 'pump', trim, pulse, '', err, saw_en, saw_ready, busy)
    if err:
        print('pump never signalled VPROG ready within %d us: no ready, or the comparator does not work' % TIMEOUT_US)
    return not err


def program(bit, pulse='200us', trim=3, pump=True, wait_ready=True, confirm=True, force=False):
    need_start()
    if not 0 <= bit < 32:
        raise ValueError('bit must be 0 to 31')
    check_trim(trim)
    code, us = pulse_cfg(pulse)
    mode = 'pump' if pump else 'nopump'
    before = read_bits() >> bit & 1
    if before:
        print('bit %d already reads 1, not programming it' % bit)
        return 1
    n, same = tried(bit, mode, trim, pulse)
    if same and not force:
        raise RuntimeError('bit %d already had %d attempt(s) at %s trim %d %s; change the setting or pass force=True'
                           % (bit, same, mode, trim, pulse))
    attempt = n + 1
    if confirm:
        q = 'Blow bit %d (word %d, column %d) on chip %s, %s, trim %d, %s pulse, attempt %d? Type the bit number to confirm: ' % (
            bit, bit >> 1, bit & 1, chip_id, mode, trim, pulse, attempt)
        if input(q).strip() != str(bit):
            print('cancelled, nothing programmed')
            return 0
    limit = STARTUP_US + TIMEOUT_US + us + 20000
    try:
        v, saw_en, saw_ready, busy = run(PROG, bit, uio(trim, code, 0 if pump else 1, 0 if wait_ready else 1), limit)
    finally:
        put(0, 0)
    err = bit_of(v, 6)
    after = bit_of(v, 5) if bit_of(v, 7) else ''
    log('program', bit, mode, trim, pulse, attempt, err, saw_en, saw_ready, busy, before, after)
    if pump and not saw_en:
        print('warning: pump EN (uo[1]) was never seen high')
    if not pump and saw_en:
        raise RuntimeError('pump EN (uo[1]) seen high in bypass mode')
    if err:
        print('aborted: VPROG ready never came (try wait_ready=False) or the command changed')
    elif after == 1:
        print('bit %d reads 1: blown' % bit)
    else:
        print('bit %d still reads 0. Do not retry at the same setting; next: a longer pulse, a higher trim, or pump=True' % bit)
    return after
