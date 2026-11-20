`timescale 1ns/1ps
// Testbench for baseline_single_mac (same vector format / output format as
// tb_axivex2_engine so the same Python comparison applies).
//   +VEC=<file> +OUT=<file>: name total_lat run_cycles retire_cycles(0) macs C[...]
// Cycle index: launch-high cycle = 0, CLEAR = 1, DONE visible at M*N*K+2.
module tb_baseline_single_mac;
    parameter M = 4, N = 4, K = 4, DATA_W = 8, ACC_W = 32;
    localparam MN = M*N;

    reg clk = 0, rst_n = 0, launch = 0;
    reg [M*K*DATA_W-1:0] a_mat = 0;
    reg [K*N*DATA_W-1:0] b_mat = 0;
    wire ready, busy, done, c_valid;
    wire [MN*ACC_W-1:0] c_flat;

    baseline_single_mac #(.M(M), .N(N), .K(K), .DATA_W(DATA_W), .ACC_W(ACC_W)) dut (
        .clk(clk), .rst_n(rst_n), .launch(launch), .a_mat(a_mat), .b_mat(b_mat),
        .ready(ready), .busy(busy), .done(done), .c_flat(c_flat), .c_valid(c_valid)
    );
    always #5 clk = ~clk;

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer errors = 0, jobs = 0, jobs_failed = 0, c0 = 0, m_run = 0, m_lat = 0, vi, n, r, nvec = 0, guard;
    reg [8*40-1:0] cur_name = "init";
    reg signed [63:0] tmpv;
    reg signed [63:0] VA [0:512*M*K-1];
    reg signed [63:0] VB [0:512*K*N-1];
    reg signed [63:0] VC [0:512*MN-1];
    reg [8*40-1:0]    VN [0:511];
    reg signed [63:0] got;
    integer vec_fd = 0, out_fd = 0;
    reg [8*256-1:0] vec_path, out_path;
    reg [1:0] st_tap;

    task err(input [8*64-1:0] msg);
        begin errors = errors + 1; if (errors <= 25) $display("  ERROR @cyc %0d [%0s]: %0s", cyc, cur_name, msg); end
    endtask

    // RUN-state cycle counter (state 2 == RUN) and busy/done consistency
    always @(negedge clk) if (rst_n) begin
        st_tap = dut.state;
        if (st_tap == 2'd2) m_run = m_run + 1;
        if (busy !== (st_tap == 2'd1 || st_tap == 2'd2)) err("busy inconsistent with state");
        if (done !== (st_tap == 2'd3)) err("done inconsistent with state");
        if (busy && c_valid) err("c_valid high while busy");
    end

    task run_vec(input integer idx);
        integer t;
        reg bad;
        begin
            cur_name = VN[idx];
            for (t = 0; t < M*K; t = t + 1) a_mat[t*DATA_W +: DATA_W] = VA[idx*M*K + t][DATA_W-1:0];
            for (t = 0; t < K*N; t = t + 1) b_mat[t*DATA_W +: DATA_W] = VB[idx*K*N + t][DATA_W-1:0];
            m_run = 0;
            launch = 1; c0 = cyc;
            @(posedge clk); #1; launch = 0;
            guard = 0;
            while (!done && guard < 4*(MN*K + 40)) begin @(posedge clk); #1; guard = guard + 1; end
            bad = 0;
            if (!done) begin err("timeout"); bad = 1; end
            else begin
                m_lat = cyc - c0;
                if (m_lat != MN*K + 2) begin err("latency != M*N*K+2"); bad = 1; end
                if (m_run != MN*K)     begin err("RUN cycles != M*N*K"); bad = 1; end
                if (!c_valid)          begin err("c_valid low in DONE"); bad = 1; end
                for (t = 0; t < MN; t = t + 1) begin
                    got = $signed(c_flat[t*ACC_W +: ACC_W]);
                    if (got !== VC[idx*MN + t]) begin err("C element != Python reference"); bad = 1; end
                end
                if (out_fd != 0) begin
                    $fwrite(out_fd, "%0s %0d %0d 0 %0d", cur_name, m_lat, m_run, m_run);
                    for (t = 0; t < MN; t = t + 1) $fwrite(out_fd, " %0d", $signed(c_flat[t*ACC_W +: ACC_W]));
                    $fwrite(out_fd, "\n");
                end
            end
            jobs = jobs + 1;
            if (bad) jobs_failed = jobs_failed + 1;
        end
    endtask

    initial begin
        if (!$value$plusargs("VEC=%s", vec_path)) begin $display("need +VEC"); $finish; end
        if ($value$plusargs("OUT=%s", out_path)) out_fd = $fopen(out_path, "w");
        vec_fd = $fopen(vec_path, "r");
        r = 1;
        while (r == 1 && nvec < 512) begin
            r = $fscanf(vec_fd, "%s", VN[nvec]);
            if (r == 1) begin
                for (n = 0; n < M*K; n = n + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VA[nvec*M*K + n] = tmpv; end
                for (n = 0; n < K*N; n = n + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VB[nvec*K*N + n] = tmpv; end
                for (n = 0; n < MN;  n = n + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VC[nvec*MN + n] = tmpv; end
                nvec = nvec + 1; r = 1;
            end
        end
        $fclose(vec_fd);
        if (nvec == 0) begin $display("no vectors read"); $display("TEST_RESULT: FAIL tb_baseline_single_mac (no vectors)"); $finish; end
        repeat (3) begin @(posedge clk); #1; end
        rst_n = 1; @(posedge clk); #1;
        for (vi = 0; vi < nvec; vi = vi + 1) begin
            run_vec(vi);
            if (vi % 3 == 0) begin @(posedge clk); #1; end   // some jobs back-to-back, some after an idle cycle
        end
        // launch while busy must be ignored: pulse launch throughout one job
        cur_name = VN[0];
        for (n = 0; n < M*K; n = n + 1) a_mat[n*DATA_W +: DATA_W] = VA[n][DATA_W-1:0];
        for (n = 0; n < K*N; n = n + 1) b_mat[n*DATA_W +: DATA_W] = VB[n][DATA_W-1:0];
        @(posedge clk); #1;
        launch = 1; c0 = cyc; m_run = 0;
        @(posedge clk); #1;
        guard = 0;
        while (!done && guard < 4*(MN*K + 40)) begin @(posedge clk); #1; guard = guard + 1; end
        launch = 0;
        if ((cyc - c0) != MN*K + 2) err("busy-launch changed the latency");
        for (n = 0; n < MN; n = n + 1) if ($signed(c_flat[n*ACC_W +: ACC_W]) !== VC[n]) err("busy-launch corrupted C");
        repeat (3) begin @(posedge clk); #1; end
        $display("tb_baseline_single_mac M=%0d N=%0d K=%0d: %0d jobs, %0d failed, %0d errors", M, N, K, jobs, jobs_failed, errors);
        if (errors == 0 && jobs_failed == 0) $display("TEST_RESULT: PASS tb_baseline_single_mac");
        else $display("TEST_RESULT: FAIL tb_baseline_single_mac");
        if (out_fd != 0) $fclose(out_fd);
        $finish;
    end
    initial begin #20_000_000; $display("TEST_RESULT: FAIL tb_baseline_single_mac (watchdog)"); $finish; end
endmodule
