/*
 * Charge pump behaviour model: VPROG is always driven high (the 3.3 V path or the pump
 * output), VPROG_OK rises STARTUP_NS after EN rises (never if never_ready is set) and
 * falls with EN, CLK_DIV toggles every HALF_NS while EN is high and is low otherwise.
 */

`timescale 1ns/1ps

module pcider_pump200 #(
    parameter STARTUP_NS = 120000,
    parameter HALF_NS = 1700
) (
    `ifdef USE_POWER_PINS
    input VDD,
    input VSS,
    `endif
    input EN,
    input [2:0] TRIM,
    inout VPROG,
    output VPROG_OK,
    output reg CLK_DIV
);

    reg boosted = 1'b0;
    reg never_ready = 1'b0;
    reg [63:0] en_at = 0;

    assign VPROG = 1'b1;
    assign VPROG_OK = boosted & ~never_ready;

    initial CLK_DIV = 1'b0;

    always @(EN)
        if (EN === 1'b1)
            en_at = $time;

    always begin
        #(HALF_NS);
        CLK_DIV = EN === 1'b1 ? ~CLK_DIV : 1'b0;
        boosted = EN === 1'b1 && $time - en_at >= STARTUP_NS;
    end

endmodule
