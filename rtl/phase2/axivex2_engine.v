// axivex2_engine: parameterized single-job systolic matrix-multiply engine.
//   C (M x N, ACC_W) = A (M x K, DATA_W) x B (K x N, DATA_W), signed.
//
// Interface (packed, row-major):
//   A[i][k] = a_mat[(i*K+k)*DATA_W +: DATA_W]
//   B[k][j] = b_mat[(k*N+j)*DATA_W +: DATA_W]
//   C[i][j] = c_flat[(i*N+j)*ACC_W  +: ACC_W]
//
// Protocol:
//   * launch (1-cycle strobe, honoured only while ready=1, i.e. !busy)
//     starts a job. a_mat/b_mat are NOT latched here: the caller must hold
//     them stable from launch until done (axivex2_top does this by reading
//     them from a bank that the host cannot write while the job runs).
//   * ready = !busy. busy = CLEAR | RUN | RETIRE. done = DONE state (1 cycle);
//     a launch is also accepted in the DONE cycle (back-to-back jobs).
//   * c_flat is the PE accumulator array itself (output-stationary): there is
//     no separate output buffer. c_valid rises with done and falls at the next
//     accepted launch; c_flat is overwritten from the CLEAR cycle onward.
//   * result_error (sticky until next launch): a PE reported a second result.
//
// Timing (start-high cycle = 0): CLEAR 1, RUN K+M+N-2+PIPE, RETIRE 1, DONE.
// Done is visible at cycle K+M+N+1+PIPE (13 for the 4x4x4, PIPE=0 default,
// identical to Phase I axivex_top).
`timescale 1ns/1ps
module axivex2_engine #(
    parameter M      = 4,
    parameter N      = 4,
    parameter K      = 4,
    parameter DATA_W = 8,
    parameter ACC_W  = 32,
    parameter PIPE   = 0
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire                  launch,
    input  wire [M*K*DATA_W-1:0] a_mat,
    input  wire [K*N*DATA_W-1:0] b_mat,

    output wire                  ready,
    output wire                  busy,
    output wire                  done,
    output wire [M*N*ACC_W-1:0]  c_flat,
    output wire                  c_valid,
    output reg                   result_error
);
    function integer clog2;
        input integer v;
        integer x;
        begin
            x = v - 1;
            for (clog2 = 0; x > 0; clog2 = clog2 + 1) x = x >> 1;
        end
    endfunction

    // ---- elaboration-time parameter validation (enforced by Verilator/Yosys/Vivado)
    generate
        if (M < 1 || N < 1 || K < 1)
            begin : g_chk_dims  $error("axivex2_engine: M, N, K must be >= 1"); end
        if (DATA_W < 2)
            begin : g_chk_dw    $error("axivex2_engine: DATA_W must be >= 2"); end
        if (ACC_W < 2*DATA_W + clog2(K))
            begin : g_chk_acc   $error("axivex2_engine: ACC_W must be >= 2*DATA_W + ceil(log2(K))"); end
        if (PIPE != 0 && PIPE != 1)
            begin : g_chk_pipe  $error("axivex2_engine: PIPE must be 0 or 1"); end
    endgenerate

    localparam LAST_CYCLE = K + M + N - 3 + PIPE;
    localparam CNT_W      = clog2(K + M + N + PIPE + 2);

    wire start_accept = launch & ~busy;
    wire clear_acc, run;
    wire [CNT_W-1:0] cycle_count;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [2:0] state;
    /* verilator lint_on UNUSEDSIGNAL */

    wire [M*DATA_W-1:0] a_data;  wire [M-1:0] a_valid, a_last;
    wire [N*DATA_W-1:0] b_data;  wire [N-1:0] b_valid, b_last;
    wire [M*N-1:0]      pe_rv;

    // ---- result tracker: one valid bit per PE, no data (data lives in the PE)
    reg  [M*N-1:0] got;
    wire           all_next = &(got | pe_rv);
    assign c_valid = &got;
    assign ready   = ~busy;

    always @(posedge clk) begin
        if (!rst_n || start_accept) begin
            got          <= {M*N{1'b0}};
            result_error <= 1'b0;
        end else begin
            got <= got | pe_rv;
            if (|(pe_rv & got)) result_error <= 1'b1;
        end
    end

    array_controller #(.CNT_W(CNT_W), .LAST_CYCLE(LAST_CYCLE)) u_ctrl (
        .clk(clk), .rst_n(rst_n), .start_accept(start_accept),
        .all_captured_next(all_next),
        .busy(busy), .done(done), .clear_acc(clear_acc), .run(run),
        .cycle_count(cycle_count), .state(state)
    );

    axivex2_sched #(.M(M), .N(N), .K(K), .DATA_W(DATA_W), .CNT_W(CNT_W), .PIPE(PIPE)) u_sched (
        .clk(clk), .rst_n(rst_n), .run(run), .cycle_count(cycle_count),
        .a_mat(a_mat), .b_mat(b_mat),
        .a_data(a_data), .a_valid(a_valid), .a_last(a_last),
        .b_data(b_data), .b_valid(b_valid), .b_last(b_last)
    );

    axivex2_array #(.M(M), .N(N), .DATA_W(DATA_W), .ACC_W(ACC_W)) u_array (
        .clk(clk), .rst_n(rst_n), .clear_acc(clear_acc),
        .a_data(a_data), .a_valid(a_valid), .a_last(a_last),
        .b_data(b_data), .b_valid(b_valid), .b_last(b_last),
        .result_flat(c_flat), .result_valid(pe_rv)
    );
endmodule
