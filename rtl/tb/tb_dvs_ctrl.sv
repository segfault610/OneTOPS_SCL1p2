// Self-checking testbench for dvs_ctrl (DVS code controller for the capacitorless LDO).
//
// * dvs_chk (below) is a cycle-by-cycle reference model of the dvs_ctrl timing spec (see the dvs_ctrl.sv header)
//   plus invariants. On every falling clock edge it compares code_out, settled and boost_en with the model and checks
//   for X/Z and for single-LSB steps at least STEP_DIV clocks apart.
// * The primary DUT (STEP_DIV 8, HINT_BOOST 3) also runs directed tests D0-D7, which check hand-computed latencies.
//   Five more DUTs with other parameters (g_sweep) share the same pins and are checked by their own model.
// * The pins change only between clock edges (1-4 or 6-9 ns into the 10 ns cycle), like an asynchronous source.
//   Latencies are counted in rising clock edges from the pin change to the output change. The current RTL takes L = 4
//   edges to accept a pin change (2-flop synchronizer + stable filter).
//
// Run (repo root):
//   Icarus:    iverilog -g2012 -o tb.vvp rtl/dvs_ctrl.sv rtl/tb/tb_dvs_ctrl.sv && vvp -n tb.vvp [+seed=N]
//   Build with Verilator: --binary --timing --top-module tb_dvs_ctrl rtl/dvs_ctrl.sv rtl/tb/tb_dvs_ctrl.sv, then run
//   obj_dir/Vtb_dvs_ctrl (no comment line may start with that tool's name: it reads it as a pragma)
// X/Z checks use (^vec) === 1'bx: Icarus 13 returns 1 for $isunknown of a concatenation even when all bits are known.
`timescale 1ns/1ps

module dvs_chk #(parameter int STEP_DIV = 8, parameter int HINT_BOOST = 3) (
    input logic       clk,
    input logic       rst_n,
    input logic [3:0] code_req,
    input logic       hint,
    input logic [3:0] code_out,
    input logic       boost_en,
    input logic       settled
);
    int errors = 0;
    // coverage, read by the top level
    int n_steps = 0, n_rev = 0, n_retarget = 0, n_sat = 0, n_rst_ramp = 0;

    // model state: s1..s3 = input synchronizer, acc = accepted {hint, code_req} (0..31), code = DAC code,
    // tmr = clocks since the ramp started or since the last step
    int s1 = 0, s2 = 0, s3 = 0, acc = 0, code = 0, tmr = 0;
    int last_dir = 0, prev_tgt = 0, in_rst = 0;

    function automatic int tgt_of(input int v);   // v = {hint, code_req}
        int t;
        t = v % 16 + (v / 16 != 0 ? HINT_BOOST : 0);
        return t > 15 ? 15 : t;
    endfunction
    function automatic int pins();
        return {27'b0, hint, code_req};
    endfunction
    function automatic int acc_now();   // the accepted {hint, code_req} that sets the target right now
        return acc;
    endfunction

    task automatic err(input string s);
        errors++;
        if (errors <= 10) $display("ERROR [STEP_DIV=%0d HINT_BOOST=%0d] t=%0t: %s", STEP_DIV, HINT_BOOST, $time, s);
    endtask

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            if (in_rst == 0 && code != tgt_of(acc_now())) n_rst_ramp++;
            in_rst = 1;
            s1 = 0; s2 = 0; s3 = 0; acc = 0; code = 0; tmr = 0; last_dir = 0; prev_tgt = 0;
        end else begin : model_step
            int t, dir;
            in_rst = 0;
            t = tgt_of(acc_now());
            if (t != prev_tgt && tmr != 0) n_retarget++;   // target moved while the step timer was running
            if (t != prev_tgt && acc_now() / 16 != 0 && acc_now() % 16 + HINT_BOOST > 15) n_sat++;
            prev_tgt = t;
            if (code == t) begin
                tmr = 0; last_dir = 0;
            end else begin
                tmr = tmr + 1;
                if (tmr == STEP_DIV) begin
                    tmr = 0;
                    dir = t > code ? 1 : -1;
                    if (last_dir != 0 && dir != last_dir) n_rev++;
                    last_dir = dir; code = code + dir; n_steps++;
                end
            end
            if (s2 == s3) acc = s2;
            s3 = s2; s2 = s1; s1 = pins();
        end
    end

    int cyc = 0, last_step = -1000000;
    logic [3:0] prev_out = '0;
    bit rst_seen = 0;   // a reset pulse can start and end between two falling edges
    always @(posedge clk) cyc++;
    always @(negedge rst_n) rst_seen = 1;
    always @(negedge clk) begin
        if ((^{code_out, boost_en, settled}) === 1'bx)
            err($sformatf("X/Z on outputs: code_out=%b boost_en=%b settled=%b", code_out, boost_en, settled));
        else begin
            if (code_out !== 4'(code)) err($sformatf("code_out=%0d, model %0d", code_out, code));
            if (boost_en !== (acc_now() / 16 != 0)) err($sformatf("boost_en=%b, model %b", boost_en, acc_now() / 16 != 0));
            if (settled !== (code == tgt_of(acc_now())))
                err($sformatf("settled=%b, model %b (code %0d, target %0d)", settled, code == tgt_of(acc_now()), code,
                              tgt_of(acc_now())));
            if (rst_n && !rst_seen && code_out != prev_out) begin   // independent of the model: slew limit
                if ((code_out > prev_out ? code_out - prev_out : prev_out - code_out) != 1)
                    err($sformatf("multi-LSB step %0d -> %0d", prev_out, code_out));
                if (cyc - last_step < STEP_DIV) err($sformatf("steps %0d clocks apart (min %0d)", cyc - last_step, STEP_DIV));
                last_step = cyc;
            end
        end
        if (!rst_n || rst_seen) last_step = -1000000;
        rst_seen = 0;
        prev_out = code_out;
    end
endmodule

module tb_dvs_ctrl;
    localparam int SD = 8, HB = 3;
    localparam int L = 4;              // edges from a pin change to its acceptance (dvs_ctrl input synchronizer)
    localparam int N_RANDOM = 20000;   // cycles of random stimulus (D7)

    logic       clk = 0, rst_n = 0, hint = 0;
    logic [3:0] code_req = '0, code_out;
    logic       boost_en, settled;
    int         cyc = 0, errors = 0, seed = 1;

    always #5 clk = ~clk;
    always @(posedge clk) cyc++;

    dvs_ctrl #(.STEP_DIV(SD), .HINT_BOOST(HB)) dut (.clk(clk), .rst_n(rst_n), .code_req(code_req), .hint(hint),
        .code_out(code_out), .boost_en(boost_en), .settled(settled));
    dvs_chk #(.STEP_DIV(SD), .HINT_BOOST(HB)) chk (.clk(clk), .rst_n(rst_n), .code_req(code_req),
        .hint(hint), .code_out(code_out), .boost_en(boost_en), .settled(settled));

    // parameter sweep: same pins, checked by the model only. STEP_DIV 1 (CW = 1), 2, 3, 5 (not powers of 2), 16;
    // HINT_BOOST 0 and 15 (limits of the allowed range)
    for (genvar g = 0; g < 5; g++) begin : g_sweep
        localparam int SDG = g == 0 ? 1 : g == 1 ? 2 : g == 2 ? 3 : g == 3 ? 5 : 16;
        localparam int HBG = g == 0 ? 3 : g == 1 ? 0 : g == 2 ? 15 : g == 3 ? 1 : 3;
        logic [3:0] co;
        logic       be, st;
        dvs_ctrl #(.STEP_DIV(SDG), .HINT_BOOST(HBG)) u_dut (.clk(clk), .rst_n(rst_n), .code_req(code_req), .hint(hint),
            .code_out(co), .boost_en(be), .settled(st));
        dvs_chk #(.STEP_DIV(SDG), .HINT_BOOST(HBG)) u_chk (.clk(clk), .rst_n(rst_n), .code_req(code_req),
            .hint(hint), .code_out(co), .boost_en(be), .settled(st));
    end

    // ---- what the primary DUT does after a pin change, seen at falling edges (cycle = cyc of the rising edge
    // that caused it)
    int         t0;                                  // cyc when the pins last changed (mid-cycle, after edge t0)
    int         n_st, st_c [64], st_v [64];          // code_out steps: cycle, new value
    int         set_fall, set_rise, n_setchg, boost_c, n_boostchg;
    logic [3:0] o_code;
    logic       o_set, o_boost;

    task automatic clear_obs();
        n_st = 0; set_fall = -1; set_rise = -1; n_setchg = 0; boost_c = -1; n_boostchg = 0;
        o_code = code_out; o_set = settled; o_boost = boost_en;   // baseline before the pins move
    endtask
    task automatic observe(input int ncyc);
        repeat (ncyc) begin
            @(negedge clk);
            if (code_out !== o_code) begin
                if (n_st < 64) begin st_c[n_st] = cyc; st_v[n_st] = int'(code_out); end
                n_st++;
            end
            if (settled !== o_set) begin
                if (settled) set_rise = cyc; else set_fall = cyc;
                n_setchg++;
            end
            if (boost_en !== o_boost) begin boost_c = cyc; n_boostchg++; end
            o_code = code_out; o_set = settled; o_boost = boost_en;
        end
    endtask
    // change the pins 2 ns after the next rising edge
    task automatic drive(input int req, input bit h);
        @(posedge clk); #2;
        clear_obs();
        code_req = 4'(req); hint = h; t0 = cyc;
    endtask
    // the pins move again one clock later (for one-clock glitches and skewed bus changes); records continue
    task automatic redrive(input int req, input bit h);
        @(posedge clk); #2;
        code_req = 4'(req); hint = h; t0 = cyc;
    endtask
    task automatic wait_code(input int v, output int e);
        int n;
        n = 0;
        do begin @(negedge clk); n++; end while (code_out !== 4'(v) && n < 400);
        e = cyc;
        if (code_out !== 4'(v)) fail($sformatf("code_out never reached %0d", v));
    endtask

    task automatic fail(input string s);
        errors++;
        if (errors <= 30) $display("FAIL t=%0t: %s", $time, s);
    endtask
    task automatic expect_eq(input string what, input int got, input int want);
        if (got != want) fail($sformatf("%s: got %0d, expected %0d", what, got, want));
    endtask
    function automatic int exp_tgt(input int r, input bit h);
        return r + (h ? HB : 0) > 15 ? 15 : r + (h ? HB : 0);
    endfunction

    // From a settled state, move the pins to (r, h) and check the whole response against hand-computed timing:
    // boost_en and the settled fall L edges after the pin change, first step L + SD edges after it, then one LSB every
    // SD edges, settled rising with the last step, nothing else.
    task automatic ramp_to(input int r, input bit h, input string tag);
        int cur, tg, d;
        bit oh;
        cur = int'(code_out); oh = hint; tg = exp_tgt(r, h); d = tg > cur ? tg - cur : cur - tg;
        if (settled !== 1'b1) fail({tag, ": not settled before the ramp"});
        drive(r, h);
        observe(L + d * SD + 2 * SD);
        if (h != oh) begin
            expect_eq({tag, ": boost_en changes"}, n_boostchg, 1);
            expect_eq({tag, ": boost_en latency"}, boost_c - t0, L);
        end else expect_eq({tag, ": boost_en changes"}, n_boostchg, 0);
        if (d == 0) begin
            expect_eq({tag, ": steps (target = code)"}, n_st, 0);
            expect_eq({tag, ": settled changes (target = code)"}, n_setchg, 0);
        end else begin
            expect_eq({tag, ": steps"}, n_st, d);
            expect_eq({tag, ": settled fall latency"}, set_fall - t0, L);
            expect_eq({tag, ": first step latency"}, st_c[0] - t0, L + SD);
            for (int i = 1; i < n_st && i < 64; i++) expect_eq({tag, ": step spacing"}, st_c[i] - st_c[i-1], SD);
            expect_eq({tag, ": settled rise = last step"}, set_rise, n_st > 0 ? st_c[(n_st > 64 ? 64 : n_st) - 1] : -1);
            expect_eq({tag, ": settled changes"}, n_setchg, 2);
        end
        expect_eq({tag, ": final code_out"}, int'(code_out), tg);
        if (settled !== 1'b1) fail({tag, ": not settled at the end"});
    endtask

    // Assert reset 3 ns after a rising edge (asynchronous), check the outputs before the next edge, release
    // mid-cycle and check the ramp back to the pins' target.
    task automatic reset_and_ramp(input string tag);
        int tg;
        tg = exp_tgt(int'(code_req), hint);
        @(posedge clk); #3; rst_n = 0;
        #1;
        expect_eq({tag, ": code_out right after async reset"}, int'(code_out), 0);
        expect_eq({tag, ": settled during reset"}, int'(settled), 1);
        expect_eq({tag, ": boost_en during reset"}, int'(boost_en), 0);
        repeat (3) @(posedge clk);
        #3; clear_obs(); rst_n = 1; t0 = cyc;
        observe(L + tg * SD + 2 * SD);
        expect_eq({tag, ": steps after reset"}, n_st, tg);
        if (tg > 0) begin
            expect_eq({tag, ": first step after reset"}, st_c[0] - t0, L + SD);
            expect_eq({tag, ": settled fall after reset"}, set_fall - t0, L);
            expect_eq({tag, ": settled rise = last step"}, set_rise, st_c[n_st - 1]);
        end
        expect_eq({tag, ": final code_out after reset"}, int'(code_out), tg);
    endtask

    function automatic int rnd(input int n);   // 0 .. n-1
        return ($random(seed) & 32'h7fff_ffff) % n;
    endfunction
    function automatic int rnd_off();          // ns into the cycle, never on a clock edge
        int o;
        o = 1 + rnd(8);
        return o >= 5 ? o + 1 : o;   // 1-4, 6-9
    endfunction

    initial begin : main
        int e, sum, chk_err;
        void'($value$plusargs("seed=%d", seed));
        $display("tb_dvs_ctrl: input latency L=%0d edges, STEP_DIV=%0d, HINT_BOOST=%0d, seed=%0d", L, SD, HB, seed);

        // D0: outputs known and at reset values while reset is asserted
        @(negedge clk);
        if ((^{code_out, boost_en, settled}) === 1'bx) fail("X/Z on outputs during reset");
        expect_eq("D0 code_out in reset", int'(code_out), 0);
        expect_eq("D0 settled in reset", int'(settled), 1);
        expect_eq("D0 boost_en in reset", int'(boost_en), 0);
        repeat (2) @(posedge clk); #3; rst_n = 1;
        repeat (3) @(posedge clk);

        // D1: every ordered pair of codes (hint 0): exact ramp timing both ways, endpoints 0 and 15
        for (int a = 0; a < 16; a++)
            for (int b = 0; b < 16; b++) begin
                ramp_to(a, 0, $sformatf("D1 %0d->%0d (from)", b, a));
                ramp_to(b, 0, $sformatf("D1 %0d->%0d", a, b));
            end
        // D1: target table, every code_req with hint rising and falling (saturation at 12+3 .. 15+3)
        for (int r = 0; r < 16; r++) begin
            ramp_to(r, 0, $sformatf("D1 req %0d", r));
            ramp_to(r, 1, $sformatf("D1 req %0d + hint", r));
            ramp_to(r, 0, $sformatf("D1 req %0d, hint off", r));
        end
        $display("D1 done: 512 ramps between all code pairs, 48 hint ramps");

        // D2: reversal mid-ramp. Ramp 0 -> 12; one clock after code 5, request 2. The step timer keeps running (spec),
        // so the next step is SD after the step to 5, and it goes down: 4, 3, 2.
        ramp_to(0, 0, "D2 start");
        drive(12, 0); wait_code(5, e);
        drive(2, 0);
        observe(L + 3 * SD + 2 * SD);
        expect_eq("D2 reversal: steps", n_st, 3);
        expect_eq("D2 reversal: first step after the step to 5", st_c[0] - e, SD);
        expect_eq("D2 reversal: first step value", st_v[0], 4);
        expect_eq("D2 reversal: last step value", st_v[2], 2);
        for (int i = 1; i < 3; i++) expect_eq("D2 reversal: step spacing", st_c[i] - st_c[i-1], SD);
        // same direction: ramp 2 -> 12, one clock after code 5 request 9: spacing stays SD through the retarget
        drive(12, 0); wait_code(5, e);
        drive(9, 0);
        observe(L + 4 * SD + 2 * SD);
        expect_eq("D2 retarget: steps", n_st, 4);
        expect_eq("D2 retarget: first step after the step to 5", st_c[0] - e, SD);
        for (int i = 1; i < 4; i++) expect_eq("D2 retarget: step spacing", st_c[i] - st_c[i-1], SD);
        expect_eq("D2 retarget: final code_out", int'(code_out), 9);

        // D3: retarget onto the current code mid-count: ramp stops, no extra step, settled after L
        ramp_to(0, 0, "D3 start");
        drive(12, 0); wait_code(5, e);
        drive(5, 0);
        observe(3 * SD);
        expect_eq("D3 stop at current code: steps", n_st, 0);
        expect_eq("D3 stop at current code: settled latency", set_rise - t0, L);
        expect_eq("D3 stop at current code: code_out", int'(code_out), 5);

        // D4: hint changes mid-ramp. Down 12 -> 4; at code 9 hint rises (target 7): stops at 7.
        ramp_to(12, 0, "D4 start");
        drive(4, 0); wait_code(9, e);
        drive(4, 1);
        observe(L + 2 * SD + 2 * SD);
        expect_eq("D4 hint rise mid-ramp: steps", n_st, 2);
        expect_eq("D4 hint rise mid-ramp: first step", st_c[0] - e, SD);
        expect_eq("D4 hint rise mid-ramp: boost_en latency", boost_c - t0, L);
        expect_eq("D4 hint rise mid-ramp: final code_out", int'(code_out), 7);
        // up 0 -> 13 (10 + hint); at code 6 hint falls (target 10): stops at 10
        ramp_to(0, 0, "D4 start 2");
        drive(10, 1); wait_code(6, e);
        drive(10, 0);
        observe(L + 4 * SD + 2 * SD);
        expect_eq("D4 hint fall mid-ramp: steps", n_st, 4);
        expect_eq("D4 hint fall mid-ramp: boost_en latency", boost_c - t0, L);
        expect_eq("D4 hint fall mid-ramp: final code_out", int'(code_out), 10);

        // D5: asynchronous reset mid-ramp and from a settled nonzero code
        ramp_to(0, 0, "D5 start");
        drive(10, 0); wait_code(4, e);
        reset_and_ramp("D5 reset mid-ramp");
        reset_and_ramp("D5 reset when settled at 10");

        // D6: input synchronizer: one-clock glitches and skewed (mixed old/new) bus values are never accepted
        begin : d6
            ramp_to(7, 0, "D6 start");
            // one-clock glitch 7 -> 15 -> 7 (one rising edge samples 15): ignored
            drive(15, 0); observe(1); redrive(7, 0); observe(L + 3 * SD);
            expect_eq("D6 one-clock glitch: steps", n_st, 0);
            expect_eq("D6 one-clock glitch: settled changes", n_setchg, 0);
            // skewed bus change 0111 -> 1000 with a one-clock mixed value 1111: only 8 is ever accepted
            drive(15, 0); observe(1); redrive(8, 0); observe(L + 3 * SD);
            expect_eq("D6 skewed change: steps", n_st, 1);
            expect_eq("D6 skewed change: step value", st_v[0], 8);
            expect_eq("D6 skewed change: first step latency", st_c[0] - t0, L + SD);
            expect_eq("D6 skewed change: settled fall latency", set_fall - t0, L);
            // hint one clock ahead of code_req: (h 0, 8) -> (1, 8) for one clock -> (1, 5). Target stays 8, and
            // boost_en follows the final value, not the mixed one
            drive(8, 1); observe(1); redrive(5, 1); observe(L + 3 * SD);
            expect_eq("D6 hint skew: steps", n_st, 0);
            expect_eq("D6 hint skew: settled changes", n_setchg, 0);
            expect_eq("D6 hint skew: boost_en changes", n_boostchg, 1);
            expect_eq("D6 hint skew: boost_en latency from the final value", boost_c - t0, L);
            ramp_to(5, 0, "D6 end");
        end

        // D7: random pins at random times within the cycle, slow and fast phases, random async resets.
        // Checked by the models (all DUTs) every cycle.
        begin : random_phase
            int stop, fast;
            stop = cyc + N_RANDOM;
            while (cyc < stop) begin
                fast = (cyc / 2000) % 2;   // alternate 2000-cycle phases of slow and fast pin changes
                repeat (fast != 0 ? 1 + rnd(3) : 1 + rnd(150)) @(posedge clk);
                repeat (rnd_off()) #1;
                if (rnd(40) == 0) begin
                    rst_n = 0;
                    repeat (1 + rnd(3)) @(posedge clk);
                    repeat (rnd_off()) #1; rst_n = 1;
                end else if (rnd(4) == 0) hint = ~hint;
                else if (rnd(3) == 0) begin code_req = 4'(rnd(16)); hint = rnd(2) != 0; end
                else code_req = 4'(rnd(16));
            end
            code_req = 0; hint = 0;
            repeat (L + 16 * 16 + 10) @(posedge clk);   // let every DUT settle (STEP_DIV up to 16)
        end
        $display("D7 done: %0d random cycles", N_RANDOM);

        // coverage of the primary model (directed + random)
        $display("coverage: %0d steps, %0d reversals, %0d retargets with the step timer running, %0d saturated targets, %0d resets mid-ramp",
                 chk.n_steps, chk.n_rev, chk.n_retarget, chk.n_sat, chk.n_rst_ramp);
        if (chk.n_rev == 0 || chk.n_retarget == 0 || chk.n_sat == 0 || chk.n_rst_ramp == 0) fail("coverage hole (see counts above)");

        chk_err = chk.errors + g_sweep[0].u_chk.errors + g_sweep[1].u_chk.errors + g_sweep[2].u_chk.errors
                + g_sweep[3].u_chk.errors + g_sweep[4].u_chk.errors;
        sum = errors + chk_err;
        if (sum == 0) $display("PASS: dvs_ctrl, %0d cycles, 6 parameter sets, model checked every cycle", cyc);
        else $display("FAIL: %0d directed errors, %0d model/invariant errors", errors, chk_err);
        $finish;
    end
endmodule
