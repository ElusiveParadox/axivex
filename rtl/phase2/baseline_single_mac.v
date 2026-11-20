// baseline_single_mac: sequential matrix multiply with ONE MAC unit.
// Same packed interface and launch/ready/done/c_valid contract as
// axivex2_engine, so both can be measured by the same testbench.
//
// States: IDLE -> CLEAR (1) -> RUN (M*N*K, one MAC per clock) -> DONE (1).
// Loop order i (rows), j (columns), k (reduction, innermost). The element
// C[i][j] is written to c_reg on its last k; a_mat/b_mat must be held stable
// until done. Output storage is M*N accumulator-wide registers, as in the
// systolic design (there it lives in the PEs).
`timescale 1ns/1ps
module baseline_single_mac #(
    parameter M      = 4,
    parameter N      = 4,
    parameter K      = 4,
    parameter DATA_W = 8,
    parameter ACC_W  = 32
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
    output reg                   c_valid
);
    function integer clog2;
        input integer v;
        integer x;
        begin
            x = v - 1;
            for (clog2 = 0; x > 0; clog2 = clog2 + 1) x = x >> 1;
        end
    endfunction
    generate
        if (ACC_W < 2*DATA_W + clog2(K))
            begin : g_chk_acc $error("baseline_single_mac: ACC_W must be >= 2*DATA_W + ceil(log2(K))"); end
    endgenerate

    localparam IW = (clog2(M) < 1) ? 1 : clog2(M);
    localparam JW = (clog2(N) < 1) ? 1 : clog2(N);
    localparam KW = (clog2(K) < 1) ? 1 : clog2(K);

    localparam [1:0] S_IDLE = 2'd0, S_CLEAR = 2'd1, S_RUN = 2'd2, S_DONE = 2'd3;
    reg [1:0]    state;
    reg [IW-1:0] ci;
    reg [JW-1:0] cj;
    reg [KW-1:0] ck;
    reg signed [ACC_W-1:0]   acc;
    reg [M*N*ACC_W-1:0]      c_reg;

    wire start_accept = launch & ~busy;
    assign busy  = (state == S_CLEAR) | (state == S_RUN);
    assign done  = (state == S_DONE);
    assign ready = ~busy;
    assign c_flat = c_reg;

    wire [31:0] ci32 = {{(32-IW){1'b0}}, ci};
    wire [31:0] cj32 = {{(32-JW){1'b0}}, cj};
    wire [31:0] ck32 = {{(32-KW){1'b0}}, ck};
    wire signed [DATA_W-1:0] a_elem = a_mat[(ci32*K + ck32)*DATA_W +: DATA_W];
    wire signed [DATA_W-1:0] b_elem = b_mat[(ck32*N + cj32)*DATA_W +: DATA_W];
    /* verilator lint_off UNUSEDSIGNAL */
    wire signed [2*DATA_W-1:0] product;
    /* verilator lint_on UNUSEDSIGNAL */
    wire signed [ACC_W-1:0] acc_next;
    mac_unit #(.DATA_W(DATA_W), .ACC_W(ACC_W)) u_mac (
        .a(a_elem), .b(b_elem), .acc_in(acc), .product(product), .acc_out(acc_next)
    );

    wire k_last = (ck32 == K-1);
    wire j_last = (cj32 == N-1);
    wire i_last = (ci32 == M-1);

    always @(posedge clk) begin
        if (!rst_n) begin
            state <= S_IDLE; ci <= 0; cj <= 0; ck <= 0; acc <= 0;
            c_reg <= {M*N*ACC_W{1'b0}}; c_valid <= 1'b0;
        end else begin
            if (start_accept) c_valid <= 1'b0;
            case (state)
                S_IDLE: if (start_accept) state <= S_CLEAR;
                S_CLEAR: begin
                    ci <= 0; cj <= 0; ck <= 0; acc <= 0;
                    c_reg <= {M*N*ACC_W{1'b0}};
                    state <= S_RUN;
                end
                S_RUN: begin
                    if (k_last) begin
                        c_reg[(ci32*N + cj32)*ACC_W +: ACC_W] <= acc_next;
                        acc <= {ACC_W{1'b0}};
                        ck  <= 0;
                        if (j_last) begin
                            cj <= 0;
                            if (i_last) begin ci <= 0; state <= S_DONE; c_valid <= 1'b1; end
                            else ci <= ci + 1'b1;
                        end else cj <= cj + 1'b1;
                    end else begin
                        acc <= acc_next;
                        ck  <= ck + 1'b1;
                    end
                end
                S_DONE: state <= start_accept ? S_CLEAR : S_IDLE;
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
