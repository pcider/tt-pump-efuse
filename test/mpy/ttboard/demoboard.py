# stand-in for the tt-micropython-firmware DemoBoard: every access goes to the cocotb testbench via HOOKS
HOOKS = {}


class Port:
    def __init__(self, name):
        self.name = name
        self.v = 0

    @property
    def value(self):
        return self.v

    @value.setter
    def value(self, v):
        self.v = v
        HOOKS[self.name](v)


class Out:
    @property
    def value(self):
        return HOOKS['uo']()


class Project:
    def __init__(self, name):
        self.name = name

    def enable(self):
        ok = HOOKS['enable'](self.name)
        if ok:
            Shuttle.enabled = self
        return ok


class Shuttle:
    enabled = None

    def __getattr__(self, name):
        return Project(name)


class DemoBoard:
    inst = None

    def __init__(self):
        self.ui_in = Port('ui')
        self.uio_in = Port('uio')
        self.uio_oe_pico = Port('oe')
        self.uo_out = Out()
        self.shuttle = Shuttle()
        self.mode = 0

    @classmethod
    def get(cls):
        if cls.inst is None:
            cls.inst = cls()
        return cls.inst

    def clock_project_PWM(self, hz):
        HOOKS['clock'](hz)

    def reset_project(self, v):
        HOOKS['reset'](v)
