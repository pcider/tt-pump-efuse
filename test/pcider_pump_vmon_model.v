// Simulation stand-in for the pcider_pump_vmon divider: VMON = VPROG / 3 is analog, so the
// model only has the ports

`default_nettype none

module pcider_pump_vmon (
`ifdef USE_POWER_PINS
    input VSS,
`endif
    inout VPROG,
    inout VMON
);
endmodule

`default_nettype wire
