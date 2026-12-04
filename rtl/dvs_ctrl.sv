`timescale 1ns/1ps
// dvs_ctrl -- 4-bit DVS controller for the OneTOPS capacitorless LDO
//
// * code_out drives the rdac4 R-string DAC in ldo_top: VOUT ~= 3.90 V + 20 mV * code_out (3.90-4.20 V; VLO and
//   STEP in scripts/gen_xschem.py)
// * Slew-limited: code_out moves one LSB at a time toward the effective target, so VREF never jumps more than one
//   20 mV DAC step (avoids loop slewing / overshoot)
// * Workload hint: while hint is high, the target is raised by HINT_BOOST LSBs (saturating at 15) so VOUT is
//   pre-raised before a heavy AI burst, and boost_en is asserted for the analog transient-boost / adaptive-bias path
// * settled = code_out has reached the effective target
//
// Timing (counted in rising clk edges after a pin change; all outputs come straight from flops, so no glitches):
// * code_req and hint are asynchronous. A change is accepted on the 4th edge after it (input synchronizer below):
//   the target, boost_en and settled update on that edge.
// * Step timer: while code_out != target, code_out steps one LSB every STEP_DIV clocks toward the target. While
//   code_out == target the timer is held clear, so the first step of a ramp from a settled state comes STEP_DIV
//   clocks after the new target is accepted (STEP_DIV + 4 edges after the pin change).
// * A target change during a ramp does not restart the timer: the next step comes when the running timer expires,
//   toward the target in effect before that edge. Steps are therefore never closer than STEP_DIV clocks, whatever the
//   inputs do. If the new target equals code_out, the ramp stops there with no further step.
// * settled == (code_out == target) on every cycle: it falls on the edge a new target is accepted and rises on the
//   edge of the last step.
// * Reset (asynchronous): code_out = 0, boost_en = 0, settled = 1, inputs re-synchronized after release.
module dvs_ctrl #(
    parameter int STEP_DIV   = 8,   // clocks per LSB step (>= 1)
    parameter int HINT_BOOST = 3    // LSBs added while hint is high (0..15)
) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic [3:0] code_req,   // requested DVS code (e.g. from ui_in), asynchronous
    input  logic       hint,       // workload hint: AI burst imminent, asynchronous
    output logic [3:0] code_out,   // to rdac4 d[3:0]
    output logic       boost_en,   // to analog boost / adaptive bias
    output logic       settled
);
    localparam int CW = (STEP_DIV > 1) ? $clog2(STEP_DIV) : 1;

    // elaboration checks (5'(HINT_BOOST) below would silently truncate 32 and above)
    if (STEP_DIV < 1) begin : g_chk_step_div
        $fatal(1, "dvs_ctrl: STEP_DIV must be >= 1");
    end
    if (HINT_BOOST < 0 || HINT_BOOST > 15) begin : g_chk_hint_boost
        $fatal(1, "dvs_ctrl: HINT_BOOST must be 0..15");
    end

    // Input synchronizer: {hint, code_req} as one 5-bit bus (the pins carry no strobe to sample it with).
    // * Each bit goes through two flops (sync1, sync2). A bit that changes close to a clock edge can resolve either
    //   way in sync1, so in sync2 each bit takes its new value on one of two consecutive edges. The bits of one bus
    //   change can therefore be one clock apart, and sync2 can hold a mixed old/new value for one clock.
    // * sync3 is sync2 one clock later. The bus is accepted (in_q) only when sync2 == sync3, i.e. it read the same on
    //   two consecutive edges. A mixed value lasts one clock, so it is never accepted, and a glitch on the pins that
    //   lasts a single clock is dropped the same way.
    // * Assumption: the pins hold each new value for at least 3 clocks (ui_in / firmware, slow changes). Shorter-lived
    //   values may be dropped, never half-applied.
    logic [4:0] sync1, sync2, sync3, in_q;
    wire  [4:0] in_d = (sync2 == sync3) ? sync2 : in_q;   // next in_q

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sync1 <= '0; sync2 <= '0; sync3 <= '0; in_q <= '0;
        end else begin
            sync1 <= {hint, code_req};
            sync2 <= sync1;
            sync3 <= sync2;
            in_q  <= in_d;
        end
    end

    function automatic logic [3:0] tgt_of(input logic [4:0] in);   // in = {hint, code_req}
        logic [4:0] s;
        s = {1'b0, in[3:0]} + (in[4] ? 5'(HINT_BOOST) : 5'd0);
        return s[4] ? 4'hF : s[3:0];
    endfunction

    wire [3:0] target   = tgt_of(in_q);
    wire [3:0] target_d = tgt_of(in_d);   // target after this edge, for the registered settled

    logic [CW-1:0] div_cnt, div_d;
    logic [3:0]    code_d;
    always_comb begin
        code_d = code_out;
        div_d  = div_cnt + 1'b1;
        if (code_out == target) begin
            div_d = '0;
        end else if (div_cnt == CW'(STEP_DIV - 1)) begin
            div_d  = '0;
            code_d = (code_out < target) ? code_out + 4'd1 : code_out - 4'd1;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            code_out <= 4'd0;
            div_cnt  <= '0;
            settled  <= 1'b1;   // code 0 = target of the reset inputs
        end else begin
            code_out <= code_d;
            div_cnt  <= div_d;
            settled  <= (code_d == target_d);
        end
    end

    assign boost_en = in_q[4];
endmodule
