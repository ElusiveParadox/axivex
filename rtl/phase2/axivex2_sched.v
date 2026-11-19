// axivex2_sched: parameterized skew scheduler (M x K by K x N).
//   t = cycle_count (0 = first RUN cycle)
//   row i    presents A[i][t-i]  while 0 <= t-i < K      (A[i][k] at t = i+k)
//   column j presents B[t-j][j]  while 0 <= t-j < K      (B[k][j] at t = j+k)
// `last` marks k = K-1 and travels with the operand through the array.
//
// PIPE = 0: purely combinational from cycle_count (Phase I behaviour).
// PIPE = 1: lane outputs are registered. Every lane is delayed by the same one
//           cycle, so relative skew (and therefore PE alignment) is unchanged;
//           the controller lengthens RUN by one cycle to cover the delay.
//           This shortens the path cycle_count -> subtract/compare -> operand
//           mux -> (edge PE multiplier) to a register -> multiplier.
//
// Matrices are packed row-major: A[i][k] = a_mat[(i*K+k)*DATA_W +: DATA_W],
//                                B[k][j] = b_mat[(k*N+j)*DATA_W +: DATA_W].
`timescale 1ns/1ps
module axivex2_sched #(
    parameter M      = 4,
    parameter N      = 4,
    parameter K      = 4,
    parameter DATA_W = 8,
    parameter CNT_W  = 4,
    parameter PIPE   = 0
) (
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire                  clk,     // used only when PIPE = 1
    input  wire                  rst_n,   // used only when PIPE = 1
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire                  run,
    input  wire [CNT_W-1:0]      cycle_count,
    input  wire [M*K*DATA_W-1:0] a_mat,
    input  wire [K*N*DATA_W-1:0] b_mat,

    output wire [M*DATA_W-1:0]   a_data,
    output wire [M-1:0]          a_valid,
    output wire [M-1:0]          a_last,
    output wire [N*DATA_W-1:0]   b_data,
    output wire [N-1:0]          b_valid,
    output wire [N-1:0]          b_last
);
    function integer clog2;
        input integer v;
        integer x;
        begin
            x = v - 1;
            for (clog2 = 0; x > 0; clog2 = clog2 + 1) x = x >> 1;
        end
    endfunction
    localparam KW = (clog2(K) < 1) ? 1 : clog2(K);

    wire signed [31:0] tcnt = {{(32-CNT_W){1'b0}}, cycle_count};

    wire [M*DATA_W-1:0] a_data_c;
    wire [M-1:0]        a_valid_c, a_last_c;
    wire [N*DATA_W-1:0] b_data_c;
    wire [N-1:0]        b_valid_c, b_last_c;

    genvar n;
    generate
        for (n = 0; n < M; n = n + 1) begin : g_row
            // widened signed difference t - n; negative means "not yet started"
            wire signed [31:0] diff = tcnt - n;
            wire in_win = run && (diff >= 0) && (diff < K);
            wire [KW-1:0] k = diff[KW-1:0];
            wire [31:0]   kx = {{(32-KW){1'b0}}, k};
            wire [DATA_W-1:0] elem = a_mat[(n*K + kx)*DATA_W +: DATA_W];
            assign a_valid_c[n] = in_win;
            assign a_last_c [n] = in_win && (diff == (K-1));
            assign a_data_c[n*DATA_W +: DATA_W] = in_win ? elem : {DATA_W{1'b0}};
        end
        for (n = 0; n < N; n = n + 1) begin : g_col
            wire signed [31:0] diff = tcnt - n;
            wire in_win = run && (diff >= 0) && (diff < K);
            wire [KW-1:0] k = diff[KW-1:0];
            wire [31:0]   kx = {{(32-KW){1'b0}}, k};
            wire [DATA_W-1:0] elem = b_mat[(kx*N + n)*DATA_W +: DATA_W];
            assign b_valid_c[n] = in_win;
            assign b_last_c [n] = in_win && (diff == (K-1));
            assign b_data_c[n*DATA_W +: DATA_W] = in_win ? elem : {DATA_W{1'b0}};
        end
    endgenerate

    generate
        if (PIPE == 0) begin : g_comb
            assign a_data = a_data_c;  assign a_valid = a_valid_c;  assign a_last = a_last_c;
            assign b_data = b_data_c;  assign b_valid = b_valid_c;  assign b_last = b_last_c;
        end else begin : g_reg
            reg [M*DATA_W-1:0] a_data_q;  reg [M-1:0] a_valid_q, a_last_q;
            reg [N*DATA_W-1:0] b_data_q;  reg [N-1:0] b_valid_q, b_last_q;
            always @(posedge clk) begin
                if (!rst_n) begin
                    a_data_q <= {M*DATA_W{1'b0}}; a_valid_q <= {M{1'b0}}; a_last_q <= {M{1'b0}};
                    b_data_q <= {N*DATA_W{1'b0}}; b_valid_q <= {N{1'b0}}; b_last_q <= {N{1'b0}};
                end else begin
                    a_data_q <= a_data_c; a_valid_q <= a_valid_c; a_last_q <= a_last_c;
                    b_data_q <= b_data_c; b_valid_q <= b_valid_c; b_last_q <= b_last_c;
                end
            end
            assign a_data = a_data_q;  assign a_valid = a_valid_q;  assign a_last = a_last_q;
            assign b_data = b_data_q;  assign b_valid = b_valid_q;  assign b_last = b_last_q;
        end
    endgenerate
endmodule
