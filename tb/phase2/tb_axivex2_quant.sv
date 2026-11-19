`timescale 1ns/1ps
// Quantizer testbench: +VEC=<file> with lines "x shift relu expected".
module tb_axivex2_quant;
    parameter IN_W = 32, OUT_W = 8, SH_W = 5;
    reg  signed [IN_W-1:0]  x = 0;
    reg         [SH_W-1:0]  shift = 0;
    reg                     relu = 0;
    wire signed [OUT_W-1:0] y;
    axivex2_quant #(.IN_W(IN_W), .OUT_W(OUT_W), .SH_W(SH_W)) dut (.x(x), .shift(shift), .relu(relu), .y(y));

    integer fd, r, checks = 0, errors = 0;
    reg [8*256-1:0] path;
    reg signed [63:0] vx, vs, vr, ve;
    initial begin
        if (!$value$plusargs("VEC=%s", path)) begin $display("need +VEC"); $finish; end
        fd = $fopen(path, "r");
        while (!$feof(fd)) begin
            r = $fscanf(fd, "%d %d %d %d\n", vx, vs, vr, ve);
            if (r == 4) begin
                x = vx[IN_W-1:0]; shift = vs[SH_W-1:0]; relu = vr[0];
                #1;
                checks = checks + 1;
                if ($signed(y) !== ve[OUT_W-1:0] && {{(64-OUT_W){y[OUT_W-1]}}, y} !== ve) begin
                    errors = errors + 1;
                    if (errors <= 20) $display("  ERROR x=%0d shift=%0d relu=%0d got %0d expected %0d", vx, vs, vr, y, ve);
                end
            end
        end
        $display("tb_axivex2_quant IN_W=%0d OUT_W=%0d SH_W=%0d: %0d checks, %0d errors", IN_W, OUT_W, SH_W, checks, errors);
        if (errors == 0 && checks > 0) $display("TEST_RESULT: PASS tb_axivex2_quant");
        else $display("TEST_RESULT: FAIL tb_axivex2_quant");
        $finish;
    end
endmodule
