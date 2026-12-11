// Blackbox for the 16 x 2 eFuse hard macro (gf180_efuse_compiler, x3 select NMOS) with the
// programming PMOS sources on a separate VPROG pin, cells prefixed pcider_pump_
// The behavioural model for simulation is test/pcider_pump_efuse_x3_16x2_model.v

`default_nettype none

/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off UNDRIVEN */
(* blackbox *)
module pcider_pump_efuse_x3_16x2 (
`ifdef USE_POWER_PINS
    inout wire VDD,
    inout wire VSS,
`endif
    inout wire VPROG,
    input wire [15:0] BIT_SEL,
    input wire [1:0] COL_PROG_N,
    input wire PRESET_N,
    input wire SENSE,
    output wire [1:0] OUT
);
endmodule
/* verilator lint_on UNDRIVEN */
/* verilator lint_on UNUSEDSIGNAL */
