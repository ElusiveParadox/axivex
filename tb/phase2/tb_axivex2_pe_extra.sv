`timescale 1ns/1ps
// Extra unit checks for axivex2_pe: misaligned valid / last markers, and the
// "result is the accumulator" contract that replaces Phase I's result register.
// (The Phase I PE testbench is also run unchanged against this module.)
module tb_axivex2_pe_extra;
    reg clk = 0, rst_n = 0, clear_acc = 0;
    reg signed [7:0] a_in = 0, b_in = 0;
    reg a_v = 0, b_v = 0, a_l = 0, b_l = 0;
    wire signed [7:0] a_out, b_out;
    wire a_vo, b_vo, a_lo, b_lo;
    wire signed [31:0] result;
    wire result_valid;
    axivex2_pe #(.DATA_W(8), .ACC_W(32)) dut (
        .clk(clk), .rst_n(rst_n), .clear_acc(clear_acc),
        .a_in(a_in), .b_in(b_in), .a_valid_in(a_v), .b_valid_in(b_v), .a_last_in(a_l), .b_last_in(b_l),
        .a_out(a_out), .b_out(b_out), .a_valid_out(a_vo), .b_valid_out(b_vo),
        .a_last_out(a_lo), .b_last_out(b_lo), .result(result), .result_valid(result_valid));
    always #5 clk = ~clk;
    integer errors = 0, checks = 0;
    task chk(input integer got, input integer exp, input [255:0] what);
        begin checks = checks + 1;
            if (got !== exp) begin errors = errors + 1; $display("FAIL %0s: got %0d expected %0d", what, got, exp); end end
    endtask
    task cyc(input integer a, input integer b, input va, input vb, input la, input lb);
        begin a_in = a; b_in = b; a_v = va; b_v = vb; a_l = la; b_l = lb; @(posedge clk); #1; end
    endtask
    initial begin
        repeat (2) @(posedge clk); #1; rst_n = 1;
        clear_acc = 1; @(posedge clk); #1; clear_acc = 0;
        chk(result, 0, "acc zero after clear");
        cyc(7, 9, 1, 0, 0, 0);  chk(result, 0, "A valid alone must not accumulate");
        cyc(7, 9, 0, 1, 0, 0);  chk(result, 0, "B valid alone must not accumulate");
        cyc(7, 9, 1, 0, 1, 1);  chk(result_valid, 0, "no result when only A is valid even with both last");
        cyc(7, 9, 0, 1, 1, 1);  chk(result_valid, 0, "no result when only B is valid even with both last");
        chk(result, 0, "still zero");
        cyc(7, 9, 1, 1, 1, 0);  chk(result, 63, "aligned pair accumulates (A last only)");
        chk(result_valid, 0, "A last without B last gives no result_valid");
        cyc(2, 3, 1, 1, 0, 1);  chk(result, 69, "second pair accumulates");
        chk(result_valid, 0, "B last without A last gives no result_valid");
        cyc(-4, 5, 1, 1, 1, 1); chk(result, 49, "final pair: result == accumulator incl. final product");
        chk(result_valid, 1, "result_valid one cycle after final MAC");
        cyc(0, 0, 0, 0, 0, 0);  chk(result_valid, 0, "result_valid drops");
        chk(result, 49, "result held (= accumulator)");
        // forwarding: after the edge that samples an input, the matching output holds it
        cyc(-5, 6, 1, 0, 1, 0);
        chk(a_out, -5, "a_out = a_in one hop later"); chk(a_vo, 1, "a_valid forwarded");
        chk(b_vo, 0, "b_valid (low) forwarded"); chk(a_lo, 1, "a_last forwarded");
        cyc(11, -12, 1, 1, 0, 1);
        chk(a_out, 11, "a_out follows a_in"); chk(b_out, -12, "b_out follows b_in");
        chk(a_vo, 1, "a_valid forwarded"); chk(b_vo, 1, "b_valid forwarded");
        chk(a_lo, 0, "a_last forwarded low"); chk(b_lo, 1, "b_last forwarded");
        // clear mid-way
        cyc(3, 3, 1, 1, 0, 0);
        clear_acc = 1; @(posedge clk); #1; clear_acc = 0;
        chk(result, 0, "clear_acc zeroes accumulator"); chk(a_vo, 0, "clear_acc zeroes forwarding valid");
        $display("tb_axivex2_pe_extra: %0d checks, %0d errors", checks, errors);
        if (errors == 0) $display("TEST_RESULT: PASS tb_axivex2_pe_extra"); else $display("TEST_RESULT: FAIL tb_axivex2_pe_extra");
        $finish;
    end
endmodule
