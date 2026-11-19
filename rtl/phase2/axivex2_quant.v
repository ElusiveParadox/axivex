// axivex2_quant: optional output requantizer (separate from the exact datapath).
//   y = saturate_OUT_W( relu?( (x + 2^(shift-1)) >>> shift ) )
//   * rounding: round-half-up (ties toward +infinity); shift == 0 adds nothing;
//     shift >= IN_W yields 0 (before relu/saturation)
//   * >>> is an arithmetic shift (floor), so negatives round consistently
//   * relu: negative results clamp to 0 before saturation
//   * saturation: to [-2^(OUT_W-1), 2^(OUT_W-1)-1]
// Combinational. Exact C values are never altered; this block only produces an
// additional narrow view of them.
`timescale 1ns/1ps
module axivex2_quant #(
    parameter IN_W  = 32,
    parameter OUT_W = 8,
    parameter SH_W  = 5
) (
    input  wire signed [IN_W-1:0]  x,
    input  wire        [SH_W-1:0]  shift,
    input  wire                    relu,
    output wire signed [OUT_W-1:0] y
);
    generate
        if (OUT_W < 2 || OUT_W > 31 || OUT_W > IN_W)
            begin : g_chk $error("axivex2_quant: need 2 <= OUT_W <= min(31, IN_W)"); end
    endgenerate

    // +2^(OUT_W-1)-1 and -2^(OUT_W-1), built bitwise at IN_W+1 bits
    localparam signed [IN_W:0] MAXV_W = {{(IN_W+1-OUT_W){1'b0}}, 1'b0, {(OUT_W-1){1'b1}}};
    localparam signed [IN_W:0] MINV_W = {{(IN_W+2-OUT_W){1'b1}}, {(OUT_W-1){1'b0}}};

    // shift >= IN_W always gives 0 for IN_W-bit inputs (x + 2^(shift-1) lies in
    // [0, 2^shift)); handled explicitly because 2^(shift-1) would not fit in
    // IN_W+1 bits and the rounding constant would silently wrap to 0.
    wire [31:0]          sh32 = {{(32-SH_W){1'b0}}, shift};
    wire                 big  = (sh32 >= IN_W);
    wire signed [IN_W:0] xe  = {x[IN_W-1], x};
    wire        [IN_W:0] one = {{IN_W{1'b0}}, 1'b1};
    wire signed [IN_W:0] rnd = (shift == {SH_W{1'b0}} || big) ? {(IN_W+1){1'b0}} : (one << (shift - 1'b1));
    wire signed [IN_W:0] sum = xe + rnd;
    wire signed [IN_W:0] sar = sum >>> shift;   // separate wire: keeps the shift arithmetic
    wire signed [IN_W:0] shf = big ? {(IN_W+1){1'b0}} : sar;
    wire signed [IN_W:0] rel = (relu && shf < 0) ? {(IN_W+1){1'b0}} : shf;

    assign y = (rel > MAXV_W) ? MAXV_W[OUT_W-1:0] :
               (rel < MINV_W) ? MINV_W[OUT_W-1:0] : rel[OUT_W-1:0];
endmodule
