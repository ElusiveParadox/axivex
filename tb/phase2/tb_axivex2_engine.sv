`timescale 1ns/1ps
// Phase II engine testbench (any M,N,K,DATA_W,ACC_W,PIPE).
//
// Plusargs
//   +VEC=<file>   vectors: name A[M*K] B[K*N] C[M*N], signed decimal, row-major
//   +OUT=<file>   per job: name total_lat run_cycles retire_cycles macs C[0..M*N-1]
//   +TRACE=<file> per-cycle trace (first +TRACE_N jobs): name c st cnt busy done cv {a b av bv last acc rv}*MN
//   +VCD=<file>   waveform
//   +SCEN         reset-in-every-state, launch-while-busy and back-to-back scenarios
//   +GAPS         randomised idle gaps between jobs (default: back-to-back in the DONE cycle)
// Cycle index: the cycle in which launch is first high = 0, CLEAR = 1,
// DONE is visible at K+M+N+1+PIPE.
module tb_axivex2_engine;
    parameter M = 4, N = 4, K = 4, DATA_W = 8, ACC_W = 32, PIPE = 0;
    localparam MN = M*N;
    localparam EXP_RUN = K + M + N - 2 + PIPE;
    localparam EXP_LAT = K + M + N + 1 + PIPE;

    reg clk = 0, rst_n = 0, launch = 0;
    reg [M*K*DATA_W-1:0] a_mat = 0;
    reg [K*N*DATA_W-1:0] b_mat = 0;
    wire ready, busy, done, c_valid, result_error;
    wire [MN*ACC_W-1:0] c_flat;

    axivex2_engine #(.M(M), .N(N), .K(K), .DATA_W(DATA_W), .ACC_W(ACC_W), .PIPE(PIPE)) dut (
        .clk(clk), .rst_n(rst_n), .launch(launch), .a_mat(a_mat), .b_mat(b_mat),
        .ready(ready), .busy(busy), .done(done), .c_flat(c_flat), .c_valid(c_valid),
        .result_error(result_error)
    );
    always #5 clk = ~clk;

    localparam [2:0] S_IDLE = 0, S_CLEAR = 1, S_RUN = 2, S_RETIRE = 3, S_DONE = 4;
    wire [2:0]  st  = dut.u_ctrl.state;
    wire [31:0] cnt = dut.u_ctrl.cycle_count;

    // ---- PE taps
    wire [MN*DATA_W-1:0] pe_a, pe_b;
    wire [MN-1:0] pe_av, pe_bv, pe_al, pe_bl, pe_rv;
    wire [MN*ACC_W-1:0] pe_acc;
    genvar gi, gj;
    generate
        for (gi = 0; gi < M; gi = gi + 1) begin : tr
            for (gj = 0; gj < N; gj = gj + 1) begin : tc
                assign pe_a [(gi*N+gj)*DATA_W +: DATA_W] = dut.u_array.g_row[gi].g_col[gj].u_pe.a_in;
                assign pe_b [(gi*N+gj)*DATA_W +: DATA_W] = dut.u_array.g_row[gi].g_col[gj].u_pe.b_in;
                assign pe_av[gi*N+gj] = dut.u_array.g_row[gi].g_col[gj].u_pe.a_valid_in;
                assign pe_bv[gi*N+gj] = dut.u_array.g_row[gi].g_col[gj].u_pe.b_valid_in;
                assign pe_al[gi*N+gj] = dut.u_array.g_row[gi].g_col[gj].u_pe.a_last_in;
                assign pe_bl[gi*N+gj] = dut.u_array.g_row[gi].g_col[gj].u_pe.b_last_in;
                assign pe_rv[gi*N+gj] = dut.u_array.g_row[gi].g_col[gj].u_pe.result_valid;
                assign pe_acc[(gi*N+gj)*ACC_W +: ACC_W] = dut.u_array.g_row[gi].g_col[gj].u_pe.acc;
            end
        end
    endgenerate

    // ---- bookkeeping
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    integer vec_fd = 0, out_fd = 0, r;   // declared before first use (stricter simulators reject use-before-declaration)
    integer errors = 0, jobs = 0, jobs_failed = 0, c0 = 0;
    reg [8*40-1:0] cur_name = "init";

    reg signed [63:0] Ai [0:M*K-1];
    reg signed [63:0] Bi [0:K*N-1];
    reg signed [63:0] Ci [0:MN-1];
    reg signed [63:0] tmpv;

    task err(input [8*64-1:0] msg);
        begin
            errors = errors + 1;
            if (errors <= 25) $display("  ERROR @cyc %0d [%0s]: %0s", cyc, cur_name, msg);
        end
    endtask

    // ---- monitor (negedge sampling)
    reg txn_active = 0;
    reg expect_rerr = 0;
    reg forcing = 0;     // fault injection active: PE result taps may be overridden by force
    integer fires [0:MN-1];
    integer pulses[0:MN-1];
    reg signed [63:0] prev_a [0:MN-1];
    reg signed [63:0] prev_b [0:MN-1];
    reg signed [63:0] prev_acc [0:MN-1];
    reg               prev_fire [0:MN-1];
    reg               prev_clear = 1, prev_rst = 1;
    integer m_run = 0, m_ret = 0, m_macs = 0, m_lat = 0;
    integer p, i0, j0, k0;
    reg signed [63:0] va, vb, vacc, expacc;

    initial begin
        for (p = 0; p < MN; p = p + 1) begin
            fires[p] = 0; pulses[p] = 0; prev_a[p] = 0; prev_b[p] = 0; prev_acc[p] = 0; prev_fire[p] = 0;
        end
    end

    integer trace_fd = 0, trace_n = 1, trace_jobs = 0;
    reg trace_on = 0;
    reg prev_clear_state = 0;
    integer mon_c0 = 0;
    reg [8*40-1:0] mon_name = "init";
    integer q;

    always @(negedge clk) begin
        if (!rst_n) begin
            txn_active = 0; trace_on = 0; prev_rst = 1;
        end else begin
            if (st == S_CLEAR && !prev_clear_state) begin
                txn_active = 1;
                mon_c0 = c0; mon_name = cur_name;
                m_run = 0; m_ret = 0; m_macs = 0;
                for (p = 0; p < MN; p = p + 1) begin fires[p] = 0; pulses[p] = 0; end
                trace_jobs = trace_jobs + 1;
                trace_on = (trace_fd != 0) && (trace_jobs <= trace_n);
            end
            if (busy !== ((st == S_CLEAR) || (st == S_RUN) || (st == S_RETIRE))) err("busy inconsistent with state");
            if (done !== (st == S_DONE)) err("done inconsistent with state");
            if (ready !== !busy) err("ready != !busy");
            if (result_error && !expect_rerr) err("duplicate result (result_error)");
            if (busy && c_valid) err("c_valid high while busy (before DONE)");
            if (st == S_RUN) m_run = m_run + 1;
            if (st == S_RETIRE) m_ret = m_ret + 1;

            if (txn_active) begin
                for (p = 0; p < MN; p = p + 1) begin
                    i0 = p / N; j0 = p % N;
                    va = $signed(pe_a[p*DATA_W +: DATA_W]);
                    vb = $signed(pe_b[p*DATA_W +: DATA_W]);
                    vacc = $signed(pe_acc[p*ACC_W +: ACC_W]);
                    if (pe_av[p] !== pe_bv[p]) err("A/B valid misaligned");
                    if (pe_al[p] !== pe_bl[p] && pe_av[p] && pe_bv[p]) err("A/B last misaligned");
                    // accumulator only changes on an aligned valid pair, and by exactly the product
                    if (!prev_clear && !prev_rst) begin
                        expacc = prev_acc[p] + (prev_fire[p] ? prev_a[p] * prev_b[p] : 64'sd0);
                        if (vacc !== expacc) err("accumulator update != prev + fire*product");
                    end
                    if (pe_av[p] && pe_bv[p]) begin
                        if (st != S_RUN) err("MAC outside RUN");
                        k0 = cnt - i0 - j0 - PIPE;
                        if (k0 < 0 || k0 >= K) err("MAC outside t=i+j+k window");
                        else begin
                            if (va !== Ai[i0*K+k0]) err("A operand != A[i][k]");
                            if (vb !== Bi[k0*N+j0]) err("B operand != B[k][j]");
                            if ((pe_al[p] && pe_bl[p]) !== (k0 == K-1)) err("last marker wrong");
                            if (fires[p] != k0) err("MAC order/duplicate");
                            fires[p] = fires[p] + 1;
                            m_macs = m_macs + 1;
                        end
                    end
                    if (pe_rv[p] && !forcing) begin
                        pulses[p] = pulses[p] + 1;
                        if (cnt != K + i0 + j0 + PIPE) err("result_valid at wrong cycle");
                        if (fires[p] != K) err("result_valid before K MACs");
                    end
                    prev_a[p] = va; prev_b[p] = vb; prev_acc[p] = vacc;
                    prev_fire[p] = pe_av[p] && pe_bv[p];
                end
                prev_clear = (st == S_CLEAR);
                prev_rst = 0;
                if (trace_on) begin
                    $fwrite(trace_fd, "%0s %0d %0d %0d %0d %0d %0d", mon_name, cyc - mon_c0, st, cnt, busy, done, c_valid);
                    for (q = 0; q < MN; q = q + 1)
                        $fwrite(trace_fd, " %0d %0d %0d %0d %0d %0d %0d",
                            $signed(pe_a[q*DATA_W +: DATA_W]), $signed(pe_b[q*DATA_W +: DATA_W]),
                            pe_av[q], pe_bv[q], pe_al[q] & pe_bl[q],
                            $signed(pe_acc[q*ACC_W +: ACC_W]), pe_rv[q]);
                    $fwrite(trace_fd, "\n");
                end
            end
            if (st == S_DONE) trace_on = 0;
        end
        prev_clear_state = (st == S_CLEAR);
    end

    // ---- stimulus helpers (called just after a posedge)
    integer n, lat_cap;
    task load_matrices;
        begin
            for (n = 0; n < M*K; n = n + 1) a_mat[n*DATA_W +: DATA_W] = Ai[n][DATA_W-1:0];
            for (n = 0; n < K*N; n = n + 1) b_mat[n*DATA_W +: DATA_W] = Bi[n][DATA_W-1:0];
        end
    endtask

    task launch_job;
        begin
            load_matrices;
            launch = 1; c0 = cyc;
            @(posedge clk); #1; launch = 0;
        end
    endtask

    integer guard;
    task finish_job;   // waits for DONE, then checks the job (we are inside the DONE cycle)
        integer bad;
        reg signed [63:0] got;
        begin
            guard = 0;
            while (!done && guard < 20*(M*N*K + 40)) begin @(posedge clk); #1; guard = guard + 1; end
            if (!done) begin err("timeout waiting for done"); jobs_failed = jobs_failed + 1; end
            else begin
                bad = 0;
                m_lat = cyc - c0;
                if (m_lat != EXP_LAT) begin err("start-to-done latency != K+M+N+1+PIPE"); bad = 1; end
                if (m_run != EXP_RUN)  begin err("RUN cycles != K+M+N-2+PIPE"); bad = 1; end
                if (m_ret != 1)        begin err("RETIRE cycles != 1"); bad = 1; end
                if (m_macs != MN*K)    begin err("MAC count != M*N*K"); bad = 1; end
                if (!c_valid)          begin err("c_valid low in DONE"); bad = 1; end
                for (n = 0; n < MN; n = n + 1) begin
                    if (pulses[n] != 1) begin err("PE result pulses != 1"); bad = 1; end
                    if (fires[n] != K)  begin err("PE MAC count != K");     bad = 1; end
                    got = $signed(c_flat[n*ACC_W +: ACC_W]);
                    if (got !== Ci[n]) begin
                        err("C element != Python reference"); bad = 1;
                        if (errors <= 25) $display("    C[%0d] got %0d expected %0d", n, got, Ci[n]);
                    end
                end
                jobs = jobs + 1;
                if (bad) jobs_failed = jobs_failed + 1;
                if (out_fd != 0) begin
                    $fwrite(out_fd, "%0s %0d %0d %0d %0d", cur_name, m_lat, m_run, m_ret, m_macs);
                    for (n = 0; n < MN; n = n + 1) $fwrite(out_fd, " %0d", $signed(c_flat[n*ACC_W +: ACC_W]));
                    $fwrite(out_fd, "\n");
                end
            end
        end
    endtask

    // ---- vectors
    reg [8*256-1:0] vec_path, out_path, trace_path, vcd_path;
    integer nvec = 0, vi, gap;
    reg gaps_mode = 0, scen = 0;
    // vector store (flat arrays; max 512 vectors)
    reg signed [63:0] VA [0:512*M*K-1];
    reg signed [63:0] VB [0:512*K*N-1];
    reg signed [63:0] VC [0:512*MN-1];
    reg [8*40-1:0]    VN [0:511];

    task set_vec(input integer idx);
        integer t;
        begin
            cur_name = VN[idx];
            for (t = 0; t < M*K; t = t + 1) Ai[t] = VA[idx*M*K + t];
            for (t = 0; t < K*N; t = t + 1) Bi[t] = VB[idx*K*N + t];
            for (t = 0; t < MN;  t = t + 1) Ci[t] = VC[idx*MN + t];
        end
    endtask

    task do_reset(input integer cycles);
        begin
            rst_n = 0; launch = 0;
            repeat (cycles) begin @(posedge clk); #1; end
            rst_n = 1;
        end
    endtask

    task read_vectors;
        integer t;
        begin
            vec_fd = $fopen(vec_path, "r");
            if (vec_fd == 0) begin $display("cannot open %0s", vec_path); $finish; end
            r = 1;
            while (r == 1 && nvec < 512) begin
                r = $fscanf(vec_fd, "%s", VN[nvec]);
                if (r == 1) begin
                    for (t = 0; t < M*K; t = t + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VA[nvec*M*K + t] = tmpv; end
                    for (t = 0; t < K*N; t = t + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VB[nvec*K*N + t] = tmpv; end
                    for (t = 0; t < MN;  t = t + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VC[nvec*MN + t] = tmpv; end
                    if (r == 1) nvec = nvec + 1; else $display("short vector line %0d", nvec);
                    r = 1;
                end
            end
            $fclose(vec_fd);
        end
    endtask

    // scenarios ---------------------------------------------------------------
    integer sc, target_state, w;
    task scenario_reset_in_state(input integer tgt);
        begin
            set_vec(0);
            // bring the engine to the target state, then reset
            if (tgt == S_IDLE) begin
                do_reset(1);
            end else begin
                launch_job;
                guard = 0;
                case (tgt)
                    S_CLEAR:  ;   // after launch_job we are already in CLEAR
                    S_RUN:    begin while (!(st == S_RUN && cnt == (K+M+N-2)/2) && guard < 200) begin @(posedge clk); #1; guard = guard + 1; end end
                    S_RETIRE: begin while (st != S_RETIRE && guard < 200) begin @(posedge clk); #1; guard = guard + 1; end end
                    S_DONE:   begin while (st != S_DONE && guard < 200) begin @(posedge clk); #1; guard = guard + 1; end end
                endcase
                do_reset(1);
            end
            @(posedge clk); #1;
            if (st !== S_IDLE) err("not IDLE after reset");
            if (busy !== 1'b0 || done !== 1'b0 || c_valid !== 1'b0) err("busy/done/c_valid not low after reset");
            // a normal job must now be exact (no stale accumulator / valid bits)
            set_vec(1 % nvec);
            launch_job; finish_job;
        end
    endtask


    task tick; begin @(posedge clk); #1; end endtask

    // fault injection: the controller/tracker defences must react to impossible PE behaviour
    integer gf;
    task scenario_fault_injection;
        begin
            // (1) a PE reports a second result -> result_error must latch; next job clears it
            set_vec(0);
            launch_job; finish_job;                       // inside the DONE cycle now
            expect_rerr = 1;
            forcing = 1;
            force dut.pe_rv = {MN{1'b1}};
            @(posedge clk); #1;
            release dut.pe_rv;
            forcing = 0;
            @(negedge clk);
            if (result_error !== 1'b1) err("duplicate result not flagged by result_error");
            tick;
            if (result_error !== 1'b1) err("result_error must stay latched until the next launch");
            set_vec(1 % nvec);
            launch_job; expect_rerr = 0; finish_job;      // launch clears it, job exact
            if (result_error !== 1'b0) err("result_error not cleared by new launch");
            // (2) the last PE's result never arrives -> controller must NOT report done
            set_vec(0);
            tick;
            forcing = 1;
            force dut.pe_rv = {MN{1'b0}};
            launch_job;
            gf = 0;
            while (gf < 3*(K+M+N+8)) begin tick; gf = gf + 1; end
            if (done !== 1'b0 || c_valid !== 1'b0) err("premature completion with missing results");
            if (busy !== 1'b1 || st !== S_RETIRE)  err("controller must wait in RETIRE for missing results");
            release dut.pe_rv;
            forcing = 0;
            do_reset(1); tick;
            set_vec(1 % nvec);
            launch_job; finish_job;                       // recovered by reset, job exact
        end
    endtask

    task scenario_busy_launch;
        begin
            set_vec(0);
            launch_job;
            // hammer launch during CLEAR/RUN/RETIRE; engine must ignore every one
            guard = 0;
            while (!done && guard < 20*(M*N*K + 40)) begin launch = 1; @(posedge clk); #1; guard = guard + 1; end
            launch = 0;
            // finish_job's bookkeeping already reflects exactly one job if none were re-triggered
            finish_job;
        end
    endtask

    initial begin
        if (!$value$plusargs("VEC=%s", vec_path)) begin $display("need +VEC=<file>"); $finish; end
        if ($value$plusargs("OUT=%s", out_path)) out_fd = $fopen(out_path, "w");
        if ($value$plusargs("TRACE=%s", trace_path)) trace_fd = $fopen(trace_path, "w");
        if (!$value$plusargs("TRACE_N=%d", trace_n)) trace_n = 1;
        if ($value$plusargs("VCD=%s", vcd_path)) begin $dumpfile(vcd_path); $dumpvars(0, tb_axivex2_engine); end
        gaps_mode = $test$plusargs("GAPS");
        scen      = $test$plusargs("SCEN");
        read_vectors;
        if (nvec == 0) begin $display("no vectors read from %0s", vec_path); $display("TEST_RESULT: FAIL tb_axivex2_engine (no vectors)"); $finish; end
        do_reset(3);
        @(posedge clk); #1;

        // main vector run: back-to-back (launch inside the DONE cycle) or random gaps
        for (vi = 0; vi < nvec; vi = vi + 1) begin
            set_vec(vi);
            if (gaps_mode && vi > 0) begin
                gap = $urandom % 5;
                repeat (gap) begin @(posedge clk); #1; end
            end
            launch_job;
            finish_job;
        end

        if (scen) begin
            scenario_reset_in_state(S_IDLE);
            scenario_reset_in_state(S_CLEAR);
            scenario_reset_in_state(S_RUN);
            scenario_reset_in_state(S_RETIRE);
            scenario_reset_in_state(S_DONE);
            scenario_busy_launch;
            scenario_fault_injection;
            // reset between back-to-back jobs: first job exact, second job exact
            set_vec(0 % nvec); launch_job; finish_job;
            set_vec(nvec - 1); launch_job; finish_job;
        end

        repeat (4) begin @(posedge clk); #1; end
        $display("tb_axivex2_engine M=%0d N=%0d K=%0d DATA_W=%0d ACC_W=%0d PIPE=%0d: %0d jobs, %0d failed, %0d errors",
                 M, N, K, DATA_W, ACC_W, PIPE, jobs, jobs_failed, errors);
        if (errors == 0 && jobs_failed == 0) $display("TEST_RESULT: PASS tb_axivex2_engine");
        else $display("TEST_RESULT: FAIL tb_axivex2_engine");
        if (out_fd != 0) $fclose(out_fd);
        if (trace_fd != 0) $fclose(trace_fd);
        $finish;
    end

    // watchdog
    initial begin #20_000_000; $display("TEST_RESULT: FAIL tb_axivex2_engine (watchdog)"); $finish; end
endmodule
