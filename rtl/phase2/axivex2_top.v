// axivex2_top: AXIVEX Phase II accelerator with a handshake host interface,
// bank-based (optionally double-buffered) input storage and a streamed result
// port. Wraps axivex2_engine.
//
// ---------------------------------------------------------------- host side
// Matrix write channel (valid/ready), one element per transfer:
//   wr_valid, wr_ready, wr_sel (0 = A, 1 = B), wr_addr, wr_data
//   A[i][k] address = i*K+k ; B[k][j] address = k*N+j (row-major).
//   wr_ready = a free bank exists AND commit_valid is low this cycle.
//   Out-of-range address: transfer is consumed, dropped, err_addr is set.
// Commit channel (valid/ready): hands the filled bank to the engine.
//   commit_ready = a free bank exists. If any A or B element of the bank was
//   never written, the commit is consumed but REJECTED (err_incomplete set,
//   the bank keeps its data, nothing is queued): no partial matrix is run.
// Result stream (valid/ready), row-major C, one element per transfer:
//   res_valid, res_ready, res_data (exact ACC_W), res_index, res_last,
//   res_q (optional requantized view when QUANT_EN=1, see q_shift/q_relu).
//   Results stay in the PE accumulators; the engine will not LAUNCH the next
//   job until the previous result stream has been fully drained.
// Errors (sticky, cleared by err_clr): {err_result, err_incomplete, err_addr}.
//
// ---------------------------------------------------------- bank scheduling
// NUM_BANKS = 2: the host fills one bank while the engine computes from the
//   other (double buffering). NUM_BANKS = 1: host and engine share one bank,
//   so loading cannot overlap compute (used as the measured counter-example).
// Jobs run strictly in commit order. A bank is released when its job is done.
// Backpressure: no free bank -> wr_ready = commit_ready = 0; results not
//   drained -> the next launch waits (and, once both banks are committed, the
//   host is stalled through wr_ready).
`timescale 1ns/1ps
module axivex2_top #(
    parameter M         = 4,
    parameter N         = 4,
    parameter K         = 4,
    parameter DATA_W    = 8,
    parameter ACC_W     = 32,
    parameter PIPE      = 0,
    parameter NUM_BANKS = 2,
    parameter QUANT_EN  = 1,
    parameter OUT_W     = 8,
    parameter SH_W      = 5,
    // Derived widths (do not override): address bits for the larger of A/B, result-index bits.
    parameter AW        = ($clog2((M*K > K*N) ? M*K : K*N) < 1) ? 1 : $clog2((M*K > K*N) ? M*K : K*N),
    parameter RW        = ($clog2(M*N) < 1) ? 1 : $clog2(M*N)
) (
    input  wire                 clk,
    input  wire                 rst_n,

    input  wire                 wr_valid,
    output wire                 wr_ready,
    input  wire                 wr_sel,
    input  wire [AW-1:0]        wr_addr,
    input  wire [DATA_W-1:0]    wr_data,

    input  wire                 commit_valid,
    output wire                 commit_ready,

    output wire                 res_valid,
    input  wire                 res_ready,
    output wire [ACC_W-1:0]     res_data,
    output wire [RW-1:0]        res_index,
    output wire                 res_last,

    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [SH_W-1:0]      q_shift,   // unused when QUANT_EN = 0
    input  wire                 q_relu,    // unused when QUANT_EN = 0
    /* verilator lint_on UNUSEDSIGNAL */
    output wire [OUT_W-1:0]     res_q,

    input  wire                 err_clr,
    output wire [2:0]           err_flags,
    output wire                 busy,
    output wire                 done,
    output wire [1:0]           jobs_queued
);

    generate
        if (NUM_BANKS != 1 && NUM_BANKS != 2)
            begin : g_chk_nb $error("axivex2_top: NUM_BANKS must be 1 or 2"); end
    endgenerate

    localparam AN = M*K;
    localparam BN = K*N;
    localparam MN = M*N;
    generate
        if (AW < $clog2((AN > BN) ? AN : BN) || RW < $clog2(MN))
            begin : g_chk_w $error("axivex2_top: AW/RW too small for the matrix sizes"); end
    endgenerate

    // ------------------------------------------------------------ bank FIFO
    reg        tail, head;      // bank the host fills / bank at the head of the queue
    reg [1:0]  count;           // committed banks not yet released (incl. running job)
    reg        launched;        // head job has been launched and is not done yet
    reg        out_pending;     // finished results not fully drained
    reg [RW-1:0] ptr;

    wire eng_ready, eng_busy, eng_done, eng_cvalid, eng_rerr;
    wire [MN*ACC_W-1:0] c_flat;

    localparam [1:0] NB2 = (NUM_BANKS == 2) ? 2'd2 : 2'd1;
    wire full = (count == NB2);
    assign wr_ready     = ~full & ~commit_valid;
    assign commit_ready = ~full;

    wire wr_fire     = wr_valid & wr_ready;
    wire commit_fire = commit_valid & commit_ready;

    wire [31:0] wr_addr32 = {{(32-AW){1'b0}}, wr_addr};
    wire addr_ok = wr_sel ? (wr_addr32 < BN) : (wr_addr32 < AN);

    wire fill_bank = (NUM_BANKS == 2) ? tail : 1'b0;
    wire head_bank = (NUM_BANKS == 2) ? head : 1'b0;

    reg [NUM_BANKS*AN*DATA_W-1:0] a_store;
    reg [NUM_BANKS*BN*DATA_W-1:0] b_store;
    reg [AN-1:0] a_wr;
    reg [BN-1:0] b_wr;

    wire complete    = (&a_wr) & (&b_wr);
    wire commit_ok   = commit_fire &  complete;
    wire commit_bad  = commit_fire & ~complete;

    always @(posedge clk) begin
        if (!rst_n) begin
            a_store <= {NUM_BANKS*AN*DATA_W{1'b0}};
            b_store <= {NUM_BANKS*BN*DATA_W{1'b0}};
            a_wr    <= {AN{1'b0}};
            b_wr    <= {BN{1'b0}};
        end else begin
            if (wr_fire && addr_ok) begin
                if (!wr_sel) begin
                    a_store[(fill_bank*AN + wr_addr32)*DATA_W +: DATA_W] <= wr_data;
                    a_wr[wr_addr32] <= 1'b1;
                end else begin
                    b_store[(fill_bank*BN + wr_addr32)*DATA_W +: DATA_W] <= wr_data;
                    b_wr[wr_addr32] <= 1'b1;
                end
            end
            if (commit_ok) begin
                a_wr <= {AN{1'b0}};
                b_wr <= {BN{1'b0}};
            end
        end
    end

    // ---------------------------------------------------------------- engine
    wire launch = (count != 2'd0) & ~launched & ~out_pending & eng_ready;

    wire [AN*DATA_W-1:0] a_mat = a_store[head_bank*AN*DATA_W +: AN*DATA_W];
    wire [BN*DATA_W-1:0] b_mat = b_store[head_bank*BN*DATA_W +: BN*DATA_W];

    axivex2_engine #(.M(M), .N(N), .K(K), .DATA_W(DATA_W), .ACC_W(ACC_W), .PIPE(PIPE)) u_eng (
        .clk(clk), .rst_n(rst_n), .launch(launch), .a_mat(a_mat), .b_mat(b_mat),
        .ready(eng_ready), .busy(eng_busy), .done(eng_done),
        .c_flat(c_flat), .c_valid(eng_cvalid), .result_error(eng_rerr)
    );

    assign busy        = eng_busy;
    assign done        = eng_done;
    assign jobs_queued = count;

    wire res_fire = res_valid & res_ready;

    always @(posedge clk) begin
        if (!rst_n) begin
            tail <= 1'b0; head <= 1'b0; count <= 2'd0;
            launched <= 1'b0; out_pending <= 1'b0; ptr <= {RW{1'b0}};
        end else begin
            count <= count + {1'b0, commit_ok} - {1'b0, eng_done};
            if (commit_ok && NUM_BANKS == 2) tail <= ~tail;
            if (launch) launched <= 1'b1;
            if (eng_done) begin
                launched <= 1'b0;
                if (NUM_BANKS == 2) head <= ~head;
                out_pending <= 1'b1;
                ptr <= {RW{1'b0}};
            end else if (res_fire) begin
                if (res_last) begin out_pending <= 1'b0; ptr <= {RW{1'b0}}; end
                else ptr <= ptr + 1'b1;
            end
        end
    end

    // ---------------------------------------------------------- result port
    wire [31:0] ptr32 = {{(32-RW){1'b0}}, ptr};
    assign res_valid = out_pending;
    assign res_index = ptr;
    assign res_last  = (ptr32 == MN-1);
    assign res_data  = c_flat[ptr32*ACC_W +: ACC_W];

    generate
        if (QUANT_EN != 0) begin : g_q
            axivex2_quant #(.IN_W(ACC_W), .OUT_W(OUT_W), .SH_W(SH_W)) u_q (
                .x(res_data), .shift(q_shift), .relu(q_relu), .y(res_q)
            );
        end else begin : g_noq
            assign res_q = {OUT_W{1'b0}};
        end
    endgenerate

    // ---------------------------------------------------------------- errors
    reg e_addr, e_incomplete, e_result;
    always @(posedge clk) begin
        if (!rst_n || err_clr) begin
            e_addr <= 1'b0; e_incomplete <= 1'b0; e_result <= 1'b0;
        end else begin
            if (wr_fire && !addr_ok) e_addr       <= 1'b1;
            if (commit_bad)          e_incomplete <= 1'b1;
            if (eng_rerr)            e_result     <= 1'b1;
        end
    end
    assign err_flags = {e_result, e_incomplete, e_addr};

    /* verilator lint_off UNUSEDSIGNAL */
    wire unused = eng_busy | eng_cvalid;
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
