// pcider_pump_vmon: VMON = VPROG/3 monitor divider (3 x ~20k ppolyf_u, ~60k total); blackbox
// The divider (pump200/layout/vmon2) is checked on its own: LVS treats it as a black box here
`default_nettype none
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off UNDRIVEN */
(* blackbox *)
module pcider_pump_vmon (
`ifdef USE_POWER_PINS
    inout wire VSS,
`endif
    inout wire VPROG,
    inout wire VMON
);
endmodule
/* verilator lint_on UNDRIVEN */
/* verilator lint_on UNUSEDSIGNAL */
