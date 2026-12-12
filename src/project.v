/*
 * Copyright (c) 2026 cider
 * SPDX-License-Identifier: Apache-2.0
 *
 * Charge-pumped eFuse: a 32-bit GF180MCU eFuse array (x3 select NMOS) whose programming
 * PMOS is supplied from an on-tile charge pump (VPROG) instead of the 3.3 V rail. The pump
 * can be bypassed, so every chip compares programming with and without the pump.
 *
 * ui_in[4:0]  bit address 0-31 (word = bit[4:1], column = bit[0]), also the readout select
 * ui_in[5]    go: a rising edge runs the command on ui_in[7:6]
 * ui_in[7:6]  command: 01 read all 32 bits, 10 program the addressed bit,
 *             11 pump only (same sequence, no fuse selected), 00 nothing.
 *             Changing the command while a program or pump-only sequence runs aborts it.
 * uio_in[2:0] pump TRIM[2:0]
 * uio_in[4:3] pulse: 0 = 200 us, 1 = 1 ms, 2 = 10 ms, 3 = 100 ms (1 MHz clk, or 10 MHz with fast)
 * uio_in[5]   nopump: keep the pump off, program through its park switch from VDD
 * uio_in[6]   noready: do not wait for the pump's VPROG ready output, startup delay only
 * uio_in[7]   fast: the clock is 10 MHz (prescaler 100 instead of 10)
 * uo_out[0]   pump CLK_DIV (straight from the pump, for frequency measurement)
 * uo_out[1]   pump EN
 * uo_out[2]   VPROG ready (synchronised)
 * uo_out[3]   pulse window (fuse current on, or the pump-only window)
 * uo_out[4]   busy
 * uo_out[5]   bit ui_in[4:0] of the last 32-bit readout
 * uo_out[6]   error: the last sequence was aborted or the pump never became ready
 * uo_out[7]   readout valid
 * ua[0]       VMON = VPROG / 3, from a 60 kohm poly divider on VPROG (monitor only)
 *
 * Every macro control (pump EN, word select, column program lines, preset and sense) is
 * gated with ena, rst_n and a 16-bit signature register that only reset loads with SIG.
 * A TT tile is power-gated and powers up with random flops and ena high, often with rst_n
 * high too; a random signature matches SIG with a chance of 1 in 65536, so until the first
 * reset no flop state can switch the pump on or open a programming PMOS. The column
 * program lines are also gated with the pulse state, the pump EN with the start, pulse and
 * hold states, and all three are cleared every clock outside those states.
 *
 * After reset, commands are accepted only once the synchronised go has been seen low (three
 * clocks after reset, when the synchroniser holds real input), so a go held high through
 * reset release cannot start a command: it needs a fresh low-to-high edge.
 */

`default_nettype none

module tt_um_pcider_pump_efuse #(
    parameter [13:0] STARTUP_TICKS = 14'd50,
    parameter [13:0] READY_TIMEOUT = 14'd1000
) (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    inout  wire [7:0] ua,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

  localparam [1:0] C_READ = 2'b01, C_DRY = 2'b11;
  localparam [2:0] S_IDLE = 3'd0, S_START = 3'd1, S_PULSE = 3'd2, S_HOLD = 3'd3,
      S_OFF = 3'd4, S_READ = 3'd5, S_DONE = 3'd6;
  localparam [15:0] SIG = 16'hA5C3;

  reg [7:0] ui_m, ui_s, uio_m, uio_s;
  reg rdy_m, rdy_s, rdy_seen, go_q;
  reg [1:0] arm_cnt;
  reg armed;

  wire [4:0] addr = ui_s[4:0];
  wire go = ui_s[5];
  wire [1:0] cmd = ui_s[7:6];

  reg [2:0] state;
  reg [1:0] cmd_l;
  reg col_l;
  reg [1:0] psel_l;
  reg nopump_l, noready_l, fast_l;
  reg [2:0] trim_l;
  reg [6:0] pre;
  reg [13:0] cnt;
  reg [3:0] word;
  reg [2:0] step;
  reg [15:0] bit_sel;
  reg [1:0] col_q;
  reg en_q;
  reg preset_n_q, sense_q;
  reg [31:0] shadow;
  reg valid, err;
  wire [15:0] sig;
  pcider_sig16 #(.SIG(SIG)) u_sig (.clk(clk), .rst_n(rst_n), .q(sig));

  wire live = ena & rst_n & (sig == SIG);
  wire in_pulse = state == S_PULSE;
  wire pump_on = state == S_START || state == S_PULSE || state == S_HOLD;
  wire pump_en = en_q & live & pump_on;
  wire [1:0] col_prog_n = ~(col_q & {2{live & in_pulse}});
  wire [15:0] bit_sel_g = bit_sel & {16{live}};
  wire preset_n_g = preset_n_q | ~live;
  wire sense_g = sense_q & live;

  wire vprog_ok;
  wire clk_div;
  wire vprog;
  wire [1:0] fuse_out;

  wire tick = pre == (fast_l ? 7'd99 : 7'd9);
  wire dry = cmd_l == C_DRY;
  wire aborted = cmd != cmd_l;
  wire ready = nopump_l | noready_l | rdy_seen;
  reg [13:0] pulse_last;
  always @(*) begin
    case (psel_l)
      2'd0: pulse_last = 14'd19;
      2'd1: pulse_last = 14'd99;
      2'd2: pulse_last = 14'd999;
      default: pulse_last = 14'd9999;
    endcase
  end

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ui_m <= 8'd0;
      ui_s <= 8'd0;
      uio_m <= 8'd0;
      uio_s <= 8'd0;
      rdy_m <= 1'b0;
      rdy_s <= 1'b0;
      rdy_seen <= 1'b0;
      go_q <= 1'b0;
      arm_cnt <= 2'd0;
      armed <= 1'b0;
      state <= S_IDLE;
      cmd_l <= 2'd0;
      col_l <= 1'b0;
      psel_l <= 2'd0;
      nopump_l <= 1'b0;
      noready_l <= 1'b0;
      fast_l <= 1'b0;
      trim_l <= 3'd0;
      pre <= 7'd0;
      cnt <= 14'd0;
      word <= 4'd0;
      step <= 3'd0;
      bit_sel <= 16'd0;
      col_q <= 2'b00;
      en_q <= 1'b0;
      preset_n_q <= 1'b1;
      sense_q <= 1'b0;
      shadow <= 32'd0;
      valid <= 1'b0;
      err <= 1'b0;
    end else begin
      ui_m <= ui_in;
      ui_s <= ui_m;
      uio_m <= uio_in;
      uio_s <= uio_m;
      rdy_m <= vprog_ok;
      rdy_s <= rdy_m;
      go_q <= go;
      if (arm_cnt != 2'd3)
        arm_cnt <= arm_cnt + 2'd1;
      else if (!go)
        armed <= 1'b1;
      pre <= tick ? 7'd0 : pre + 7'd1;
      if (!in_pulse)
        col_q <= 2'b00;
      if (!pump_on)
        en_q <= 1'b0;
      case (state)
        S_IDLE: begin
          col_q <= 2'b00;
          en_q <= 1'b0;
          bit_sel <= 16'd0;
          preset_n_q <= 1'b1;
          sense_q <= 1'b0;
          if (armed && go && !go_q && cmd != 2'd0) begin
            cmd_l <= cmd;
            fast_l <= uio_s[7];
            valid <= 1'b0;
            word <= 4'd0;
            step <= 3'd0;
            if (cmd == C_READ) begin
              state <= S_READ;
            end else begin
              col_l <= addr[0];
              trim_l <= uio_s[2:0];
              psel_l <= uio_s[4:3];
              nopump_l <= uio_s[5];
              noready_l <= uio_s[6];
              err <= 1'b0;
              rdy_seen <= 1'b0;
              en_q <= !uio_s[5];
              bit_sel <= cmd == C_DRY ? 16'd0 : 16'd1 << addr[4:1];
              pre <= 7'd0;
              cnt <= 14'd0;
              state <= S_START;
            end
          end
        end
        S_START: begin
          if (tick && cnt != 14'h3fff)
            cnt <= cnt + 14'd1;
          if (cnt >= STARTUP_TICKS && rdy_s)
            rdy_seen <= 1'b1;
          if (aborted) begin
            err <= 1'b1;
            en_q <= 1'b0;
            state <= S_OFF;
          end else if (cnt >= STARTUP_TICKS && ready) begin
            pre <= 7'd0;
            cnt <= 14'd0;
            col_q <= dry ? 2'b00 : 2'b01 << col_l;
            state <= S_PULSE;
          end else if (cnt >= STARTUP_TICKS + READY_TIMEOUT) begin
            err <= 1'b1;
            state <= S_OFF;
          end
        end
        S_PULSE: begin
          if (tick)
            cnt <= cnt + 14'd1;
          if (aborted || (tick && cnt == pulse_last)) begin
            col_q <= 2'b00;
            err <= aborted;
            state <= S_HOLD;
          end
        end
        S_HOLD: state <= S_OFF;
        S_OFF: begin
          en_q <= 1'b0;
          bit_sel <= 16'd0;
          word <= 4'd0;
          step <= 3'd0;
          state <= S_READ;
        end
        S_READ: begin
          step <= step + 3'd1;
          case (step)
            3'd0: begin
              preset_n_q <= 1'b0;
              sense_q <= 1'b0;
            end
            3'd1: sense_q <= 1'b1;
            3'd2: preset_n_q <= 1'b1;
            3'd3: bit_sel <= 16'd1 << word;
            3'd6: begin
              shadow[{word, 1'b0} +: 2] <= fuse_out;
              sense_q <= 1'b0;
            end
            3'd7: begin
              bit_sel <= 16'd0;
              word <= word + 4'd1;
              if (word == 4'd15) begin
                valid <= 1'b1;
                state <= S_DONE;
              end
            end
            default: ;
          endcase
        end
        default: begin
          bit_sel <= 16'd0;
          if (!go)
            state <= S_IDLE;
        end
      endcase
    end
  end

  pcider_pump200 u_pump (
      .EN(pump_en),
      .TRIM(trim_l),
      .VPROG(vprog),
      .VPROG_OK(vprog_ok),
      .CLK_DIV(clk_div)
  );

  pcider_pump_efuse_x3_16x2 u_efuse (
      .VPROG(vprog),
      .BIT_SEL(bit_sel_g),
      .COL_PROG_N(col_prog_n),
      .PRESET_N(preset_n_g),
      .SENSE(sense_g),
      .OUT(fuse_out)
  );

  pcider_pump_vmon u_vmon (
      .VPROG(vprog),
      .VMON(ua[0])
  );

  wire _unused = &{ua[7:1], 1'b0};

  wire busy = state != S_IDLE && state != S_DONE;

  assign uo_out = {valid, err, shadow[addr], busy, state == S_PULSE, rdy_s, pump_en, clk_div};
  assign uio_out = 8'd0;
  assign uio_oe = 8'd0;

endmodule

// 16-bit signature register: only reset loads it (with SIG), after that every flop holds its
// value. Synthesis folds a register that only holds its reset value into a constant, so for
// synthesis the flops are standard cells instantiated directly (set flops for 1 bits, reset
// flops for 0 bits, D tied to Q); simulation uses the behavioural form.
module pcider_sig16 #(
    parameter [15:0] SIG = 16'hA5C3
) (
    input  wire        clk,
    input  wire        rst_n,
    output wire [15:0] q
);
`ifdef SYNTHESIS
  genvar i;
  generate
    for (i = 0; i < 16; i = i + 1) begin : g_bit
      if (SIG[i]) begin : g_one
        gf180mcu_fd_sc_mcu7t5v0__dffsnq_1 u_ff (.CLK(clk), .D(q[i]), .SETN(rst_n), .Q(q[i]));
      end else begin : g_zero
        gf180mcu_fd_sc_mcu7t5v0__dffrnq_1 u_ff (.CLK(clk), .D(q[i]), .RN(rst_n), .Q(q[i]));
      end
    end
  endgenerate
`else
  reg [15:0] r;
  always @(posedge clk or negedge rst_n)
    if (!rst_n)
      r <= SIG;
  assign q = r;
`endif
endmodule
