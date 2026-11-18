// axivex2_pe: Phase II processing element.
//
// Same timing contract as rtl/processing_element.v (Phase I), minus the
// duplicate `result` register: after the final MAC the accumulator already
// holds C[i][j] and is not modified again until the next clear, so `result`
// is simply the accumulator. result_valid is high for exactly one cycle,
// the cycle after the final MAC (same cycle Phase I raised result_valid).
// Removes ACC_W flip-flops per PE; measured effect is in reports/benchmarks.
//
//   clear_acc / rst_n (sync, active low): zero acc, forwarding regs, result_valid.
//   a_out/b_out (+valid/last) are registered copies of the inputs (1 hop/clk).
//   fire = a_valid_in & b_valid_in : acc <= acc + a_in*b_in (sign-extended).
//   fire & a_last_in & b_last_in   : result_valid <= 1 for the next cycle.
`timescale 1ns/1ps
module axivex2_pe #(
    parameter DATA_W = 8,
    parameter ACC_W  = 32
) (
    input  wire                     clk,
    input  wire                     rst_n,
    input  wire                     clear_acc,

    input  wire signed [DATA_W-1:0] a_in,
    input  wire signed [DATA_W-1:0] b_in,
    input  wire                     a_valid_in,
    input  wire                     b_valid_in,
    input  wire                     a_last_in,
    input  wire                     b_last_in,

    output reg  signed [DATA_W-1:0] a_out,
    output reg  signed [DATA_W-1:0] b_out,
    output reg                      a_valid_out,
    output reg                      b_valid_out,
    output reg                      a_last_out,
    output reg                      b_last_out,

    output wire signed [ACC_W-1:0]  result,
    output reg                      result_valid
);
    reg  signed [ACC_W-1:0]    acc;
    /* verilator lint_off UNUSEDSIGNAL */
    wire signed [2*DATA_W-1:0] product;   // debug tap (testbench / waveform)
    /* verilator lint_on UNUSEDSIGNAL */
    wire signed [ACC_W-1:0]    acc_next;

    mac_unit #(.DATA_W(DATA_W), .ACC_W(ACC_W)) u_mac (
        .a(a_in), .b(b_in), .acc_in(acc), .product(product), .acc_out(acc_next)
    );

    wire fire = a_valid_in & b_valid_in;
    wire last = a_last_in  & b_last_in;

    assign result = acc;

    always @(posedge clk) begin
        if (!rst_n || clear_acc) begin
            a_out        <= {DATA_W{1'b0}};
            b_out        <= {DATA_W{1'b0}};
            a_valid_out  <= 1'b0;
            b_valid_out  <= 1'b0;
            a_last_out   <= 1'b0;
            b_last_out   <= 1'b0;
            acc          <= {ACC_W{1'b0}};
            result_valid <= 1'b0;
        end else begin
            a_out        <= a_in;
            b_out        <= b_in;
            a_valid_out  <= a_valid_in;
            b_valid_out  <= b_valid_in;
            a_last_out   <= a_last_in;
            b_last_out   <= b_last_in;
            result_valid <= 1'b0;
            if (fire) begin
                acc <= acc_next;
                if (last) result_valid <= 1'b1;
            end
        end
    end
endmodule
