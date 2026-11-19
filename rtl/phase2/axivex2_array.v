// axivex2_array: parameterized M x N output-stationary mesh of axivex2_pe.
// A enters on the west edge of each row and moves east; B enters on the north
// edge of each column and moves south. Every hop is a PE register.
//
// Flat index of PE(i,j), of result C[i][j] and of result_valid bit: i*N+j.
// Edge lanes: a_data[i*DATA_W +: DATA_W] (row i), b_data[j*DATA_W +: DATA_W] (column j).
`timescale 1ns/1ps
module axivex2_array #(
    parameter M      = 4,
    parameter N      = 4,
    parameter DATA_W = 8,
    parameter ACC_W  = 32
) (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    clear_acc,

    input  wire [M*DATA_W-1:0]     a_data,
    input  wire [M-1:0]            a_valid,
    input  wire [M-1:0]            a_last,
    input  wire [N*DATA_W-1:0]     b_data,
    input  wire [N-1:0]            b_valid,
    input  wire [N-1:0]            b_last,

    output wire [M*N*ACC_W-1:0]    result_flat,
    output wire [M*N-1:0]          result_valid
);
    // East/south edge outputs are intentionally unconnected downstream.
    /* verilator lint_off UNUSEDSIGNAL */
    wire [M*(N+1)*DATA_W-1:0] a_link;
    wire [M*(N+1)-1:0]        av_link;
    wire [M*(N+1)-1:0]        al_link;
    wire [(M+1)*N*DATA_W-1:0] b_link;
    wire [(M+1)*N-1:0]        bv_link;
    wire [(M+1)*N-1:0]        bl_link;
    /* verilator lint_on UNUSEDSIGNAL */

    genvar i, j;
    generate
        for (i = 0; i < M; i = i + 1) begin : g_west
            assign a_link [(i*(N+1))*DATA_W +: DATA_W] = a_data[i*DATA_W +: DATA_W];
            assign av_link[i*(N+1)] = a_valid[i];
            assign al_link[i*(N+1)] = a_last[i];
        end
        for (j = 0; j < N; j = j + 1) begin : g_north
            assign b_link [j*DATA_W +: DATA_W] = b_data[j*DATA_W +: DATA_W];
            assign bv_link[j] = b_valid[j];
            assign bl_link[j] = b_last[j];
        end

        for (i = 0; i < M; i = i + 1) begin : g_row
            for (j = 0; j < N; j = j + 1) begin : g_col
                axivex2_pe #(.DATA_W(DATA_W), .ACC_W(ACC_W)) u_pe (
                    .clk(clk), .rst_n(rst_n), .clear_acc(clear_acc),
                    .a_in       (a_link [(i*(N+1)+j)*DATA_W +: DATA_W]),
                    .a_valid_in (av_link[i*(N+1)+j]),
                    .a_last_in  (al_link[i*(N+1)+j]),
                    .a_out      (a_link [(i*(N+1)+j+1)*DATA_W +: DATA_W]),
                    .a_valid_out(av_link[i*(N+1)+j+1]),
                    .a_last_out (al_link[i*(N+1)+j+1]),
                    .b_in       (b_link [(i*N+j)*DATA_W +: DATA_W]),
                    .b_valid_in (bv_link[i*N+j]),
                    .b_last_in  (bl_link[i*N+j]),
                    .b_out      (b_link [((i+1)*N+j)*DATA_W +: DATA_W]),
                    .b_valid_out(bv_link[(i+1)*N+j]),
                    .b_last_out (bl_link[(i+1)*N+j]),
                    .result      (result_flat[(i*N+j)*ACC_W +: ACC_W]),
                    .result_valid(result_valid[i*N+j])
                );
            end
        end
    endgenerate
endmodule
