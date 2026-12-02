// accel_top.sv - self-testing INT8 matrix-multiply accelerator wrapper (OneTOPS-SCL test load)
//
// Wraps the MIT-licensed tiny-tpu systolic array (third_party/tiny-tpu, (c) 2026 Dineth Hettiarachchi)
// with a small controller + built-in self-test: pseudo-random weights/activations (xorshift32),
// stream STREAM_LEN activation vectors, fold every cycle's south-edge column sum into a 32-bit rotate-xor signature and compare
// it with a golden value. Run it at different DVS codes / clocks to find the minimum passing VDD.
`default_nettype none

module accel_top #(
    parameter int N          = 2,
    parameter int DW         = 8,             // operand width (INT8 default; INT4 etc. to save area)
    parameter int ACC_W      = 2*DW + $clog2(N) + 1,  // exact: N products of (2^(DW-1))^2
    parameter int STREAM_LEN = 32,
    parameter logic [31:0] SEED = 32'hC0FFEE01,
    parameter logic [31:0] GOLD = 32'h514CCFE2  // golden signature = tb_accel_top model
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,       // pulse (sampled on clk): run one self-test
    output logic        busy,
    output logic        done,        // sticky until next start
    output logic        pass,        // valid when done
    input  logic [1:0]  sig_sel,     // which byte of the signature to show
    output logic [7:0]  sig_byte,
    output logic [15:0] run_count    // completed runs (for throughput / activity)
);
    typedef enum logic [2:0] {S_IDLE, S_CLR, S_LOAD, S_RUN, S_DRAIN, S_CHECK, S_DONE} st_t;
    st_t st;
    logic [7:0]  cnt;
    logic [31:0] rnd, sig;

    logic arr_rst_n, load_w;
    logic signed [DW-1:0] w_col [N];
    logic signed [DW-1:0] a_vec [N];
    logic signed [DW-1:0] a_dly [N][N];
    logic signed [DW-1:0] a_west [N];
    logic signed [ACC_W-1:0] psum_south [N];
    logic signed [DW-1:0] dbg_w [N][N], dbg_a [N][N];
    logic signed [ACC_W-1:0] dbg_p [N][N];

    wire running = (st == S_RUN);

    for (genvar i = 0; i < N; i++) begin : g_in
        assign w_col[i] = rnd[DW*(i%(32/DW)) +: DW];
        // row i delayed by i cycles (diagonal skew); a_dly[i][0] is the 1-cycle-delayed copy
        if (i == 0) begin : g_r0
            assign a_west[i] = a_vec[i];
        end else begin : g_ri
            assign a_west[i] = a_dly[i][i-1];
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int i = 0; i < N; i++) begin a_vec[i] <= '0; for (int k = 0; k < N; k++) a_dly[i][k] <= '0; end
        end else begin
            for (int i = 0; i < N; i++) begin
                // registered activations: keeps the FSM decode + mux out of the multiply-accumulate path (timing at
                // 40 ns on SCL ss); the stream reaches the array one cycle later (tb OFS 3)
                a_vec[i] <= running ? rnd[DW*(i%(32/DW)) +: DW] : '0;
                a_dly[i][0] <= a_vec[i];
                for (int k = 1; k < N; k++) a_dly[i][k] <= a_dly[i][k-1];
            end
        end
    end

    systolic_array #(.N(N), .DATA_W(DW), .ACC_W(ACC_W), .PIPE_MUL(1)) u_array (   // registered product: 40 ns at SCL ss
        .clk(clk), .rst_n(arr_rst_n), .load_weight(load_w), .weight_col(w_col),
        .act_west(a_west), .psum_south(psum_south),
        .dbg_weight(dbg_w), .dbg_act(dbg_a), .dbg_psum(dbg_p));

    assign arr_rst_n = rst_n & (st != S_CLR);
    assign load_w    = (st == S_LOAD);
    assign busy      = (st != S_IDLE) && (st != S_DONE);

    logic signed [ACC_W+2:0] colsum, ext;
    always_comb begin
        colsum = '0;
        for (int j = 0; j < N; j++) begin
            ext    = psum_south[j];   // sign-extends
            colsum = colsum + ext;
        end
    end
    // registered column sum: the sum and the signature fold are separate cycles (timing at 40 ns on SCL ss;
    // colsum's sign bit also fans out to sig[31:ACC_W+3]). Folds one cycle later: tb OFS 5.
    logic signed [ACC_W+2:0] colsum_q;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) colsum_q <= '0; else colsum_q <= colsum;
    wire signed [31:0] colsum32 = colsum_q;
    wire [31:0] sig_nxt = {sig[30:0], sig[31]} ^ colsum32;

    // xorshift32 step
    function automatic [31:0] xs(input [31:0] x);
        reg [31:0] a, b;
        begin
            a = x ^ (x << 13);
            b = a ^ (a >> 17);
            xs = b ^ (b << 5);
        end
    endfunction

    // rnd steps every cycle and reloads SEED during S_CLR, so LOAD starts from SEED as before. The reload select is a
    // registered flag kept as one copy per byte: each drives the 8 flops of its byte only (a single decoded select
    // fanned out to all 32 flops across the die needed a ~30 ns buffer chain at SCL ss).
    // (scripts/syn_accel.sh marks the accel_ff flops keep, so synthesis does not merge the copies back into one)
    logic [3:0] ld_seed, sig_en;
    wire        to_clr = (st == S_IDLE || st == S_DONE) && start;   // next state is S_CLR
    wire [31:0] rnd_xs = xs(rnd);
    // sig_en == (st is S_RUN or S_DRAIN), registered from the next-state condition, same per-byte copies
    wire        sig_en_d = (st == S_LOAD && cnt == 8'(N-1)) || st == S_RUN || (st == S_DRAIN && cnt != 8'(2*N+2));
    for (genvar b = 0; b < 4; b++) begin : g_ld
        accel_ff u_ld (.clk(clk), .rst_n(rst_n), .d(to_clr), .q(ld_seed[b]));
        accel_ff u_en (.clk(clk), .rst_n(rst_n), .d(sig_en_d), .q(sig_en[b]));
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) rnd <= SEED;
        else for (int b = 0; b < 4; b++) rnd[8*b +: 8] <= ld_seed[b] ? SEED[8*b +: 8] : rnd_xs[8*b +: 8];
    end
    // signature: cleared in S_CLR, folds in S_RUN / S_DRAIN, holds otherwise
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) sig <= '0;
        else for (int b = 0; b < 4; b++)
            if (ld_seed[b])     sig[8*b +: 8] <= '0;
            else if (sig_en[b]) sig[8*b +: 8] <= sig_nxt[8*b +: 8];
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= S_IDLE; cnt <= '0; done <= 1'b0; pass <= 1'b0; run_count <= '0;
        end else begin
            case (st)
                S_IDLE, S_DONE: if (start) begin
                    st <= S_CLR; cnt <= '0; done <= 1'b0; pass <= 1'b0;
                end
                S_CLR:  begin st <= S_LOAD; cnt <= '0; end
                S_LOAD: begin
                    cnt <= cnt + 1'b1;
                    if (cnt == 8'(N-1)) begin st <= S_RUN; cnt <= '0; end
                end
                S_RUN: begin
                    cnt <= cnt + 1'b1;
                    if (cnt == 8'(STREAM_LEN-1)) begin st <= S_DRAIN; cnt <= '0; end
                end
                S_DRAIN: begin
                    cnt <= cnt + 1'b1;
                    if (cnt == 8'(2*N+2)) st <= S_CHECK;
                end
                // compare the stored signature one cycle later: keeps the column-sum adder and the 32-bit compare
                // in separate cycles (timing at 40 ns on SCL ss). done and pass still rise together.
                S_CHECK: begin st <= S_DONE; done <= 1'b1; pass <= (sig == GOLD); run_count <= run_count + 1'b1; end
                default: st <= S_IDLE;
            endcase
        end
    end

    assign sig_byte = sig[8*sig_sel +: 8];
endmodule
// one flop, for deliberately duplicated control flops (scripts/syn_accel.sh keeps them unmerged after flattening)
module accel_ff (input logic clk, input logic rst_n, input logic d, output logic q);
    always_ff @(posedge clk or negedge rst_n) if (!rst_n) q <= 1'b0; else q <= d;
endmodule

`default_nettype wire
