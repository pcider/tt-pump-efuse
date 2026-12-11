// Blackbox for the charge-pump hard macro (VPROG supply for the eFuse programming PMOS)
// The behavioural model for simulation is test/pcider_pump_cp_model.v

`default_nettype none

/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off UNDRIVEN */
(* blackbox *)
module pcider_pump_cp (
`ifdef USE_POWER_PINS
    inout wire VDD,
    inout wire VSS,
`endif
    input wire EN,
    input wire [2:0] TRIM,
    inout wire VPROG,
    output wire VPROG_OK,
    output wire CLK_DIV
);
endmodule
/* verilator lint_on UNDRIVEN */
/* verilator lint_on UNUSEDSIGNAL */
