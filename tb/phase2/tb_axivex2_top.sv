`timescale 1ns/1ps
// Phase II handshake top-level testbench.
//
// Plusargs
//   +VEC=<file>      job vectors (name A B C), first +NJOBS jobs are streamed
//   +NJOBS=<n>       number of jobs (default: all)
//   +WSTALL=<pct>    probability (%) of an idle gap before each write transfer
//   +RSTALL=<pct>    probability (%) that res_ready is low in a cycle
//   +CSTALL=<pct>    probability (%) of an idle gap before the commit
//   +SHUF            write elements in a random order
//   +REWRITE         write a wrong value first, then the correct one
//   +SEED=<n>        $urandom seed (default 1)
//   +QSHIFT=<n> +QRELU=<0|1>   requantizer controls held during the run
//   +LOG=<file>      per-cycle log (inputs then outputs) used by the Python and Digital Twin cross-checks
//   +OUT=<file>      per-job timing: j first_write commit launch done first_res last_res
//   +SCEN            error / backpressure / reset scenarios (after the streamed run)
//   +VCD=<file>
module tb_axivex2_top;
    parameter M = 4, N = 4, K = 4, DATA_W = 8, ACC_W = 32, PIPE = 0, NUM_BANKS = 2,
              QUANT_EN = 1, OUT_W = 8, SH_W = 5;
    localparam AN = M*K, BN = K*N, MN = M*N;
    function integer clog2; input integer v; integer x; begin x = v - 1; for (clog2 = 0; x > 0; clog2 = clog2 + 1) x = x >> 1; end endfunction
    localparam AW = (clog2((AN > BN) ? AN : BN) < 1) ? 1 : clog2((AN > BN) ? AN : BN);
    localparam RW = (clog2(MN) < 1) ? 1 : clog2(MN);

    reg clk = 0, rst_n = 0;
    reg wr_valid = 0, wr_sel = 0, commit_valid = 0, res_ready = 0, err_clr = 0, q_relu = 0;
    reg [AW-1:0] wr_addr = 0;
    reg [DATA_W-1:0] wr_data = 0;
    reg [SH_W-1:0] q_shift = 0;
    wire wr_ready, commit_ready, res_valid, res_last, busy, done;
    wire [ACC_W-1:0] res_data;
    wire [RW-1:0] res_index;
    wire [OUT_W-1:0] res_q;
    wire [2:0] err_flags;
    wire [1:0] jobs_queued;

    axivex2_top #(.M(M), .N(N), .K(K), .DATA_W(DATA_W), .ACC_W(ACC_W), .PIPE(PIPE), .NUM_BANKS(NUM_BANKS),
                  .QUANT_EN(QUANT_EN), .OUT_W(OUT_W), .SH_W(SH_W)) dut (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_sel(wr_sel), .wr_addr(wr_addr), .wr_data(wr_data),
        .commit_valid(commit_valid), .commit_ready(commit_ready),
        .res_valid(res_valid), .res_ready(res_ready), .res_data(res_data), .res_index(res_index), .res_last(res_last),
        .q_shift(q_shift), .q_relu(q_relu), .res_q(res_q),
        .err_clr(err_clr), .err_flags(err_flags), .busy(busy), .done(done), .jobs_queued(jobs_queued));
    always #5 clk = ~clk;

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    integer errors = 0;
    reg [8*48-1:0] ctx = "init";
    task err(input [8*64-1:0] msg);
        begin errors = errors + 1; if (errors <= 30) $display("  ERROR @cyc %0d [%0s]: %0s", cyc, ctx, msg); end
    endtask

    // ---------------- vectors
    reg signed [63:0] tmpv;
    reg signed [63:0] VA [0:511*M*K];
    reg signed [63:0] VB [0:511*K*N];
    reg signed [63:0] VC [0:511*MN];
    integer nvec = 0, njobs = 0, vec_fd = 0, r, n, t;
    reg [8*256-1:0] vec_path, log_path, out_path, vcd_path;
    reg [8*40-1:0] tmpname;
    integer log_fd = 0, out_fd = 0;
    integer wstall = 0, rstall = 0, cstall = 0;
    reg shuf = 0, rewrite = 0, scen = 0;

    task read_vectors;
        begin
            vec_fd = $fopen(vec_path, "r");
            if (vec_fd == 0) begin $display("cannot open vectors"); $finish; end
            r = 1;
            while (r == 1 && nvec < 511) begin
                r = $fscanf(vec_fd, "%s", tmpname);
                if (r == 1) begin
                    for (t = 0; t < M*K; t = t + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VA[nvec*M*K + t] = tmpv; end
                    for (t = 0; t < K*N; t = t + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VB[nvec*K*N + t] = tmpv; end
                    for (t = 0; t < MN;  t = t + 1) begin r = $fscanf(vec_fd, " %d", tmpv); VC[nvec*MN + t] = tmpv; end
                    nvec = nvec + 1; r = 1;
                end
            end
            $fclose(vec_fd);
        end
    endtask

    // ---------------- per-cycle log (sampled mid-cycle, inputs already applied)
    always @(negedge clk) if (log_fd != 0) begin
        $fwrite(log_fd, "%0d %0d %0d %0d %0d %0d %0d %0d %0d %0d | %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d\n",
            rst_n, wr_valid, wr_sel, wr_addr, $signed(wr_data), commit_valid, res_ready, err_clr, q_shift, q_relu,
            wr_ready, commit_ready, res_valid, res_index, res_last, $signed(res_data), $signed(res_q), busy, done, jobs_queued, err_flags);
    end

    // ---------------- protocol assertions (every cycle)
    reg [1:0] prev_q = 0;
    integer writes_while_busy = 0, wr_total = 0, done_count = 0, commits_ok = 0;
    always @(negedge clk) if (rst_n) begin
        if (jobs_queued > NUM_BANKS) err("jobs_queued exceeds NUM_BANKS");
        if (jobs_queued == NUM_BANKS && (wr_ready || commit_ready)) err("ready high with no free bank");
        if (commit_valid && wr_ready) err("wr_ready high while commit_valid");
        if (busy && res_valid) err("result stream valid while engine busy");
        if (busy && done) err("busy and done together");
        if (res_valid && (res_index !== dut.ptr)) err("res_index != ptr");
        if (res_valid && (res_last !== (res_index == MN-1))) err("res_last wrong");
        if (QUANT_EN != 0 && res_valid) begin
            // requantizer is checked bit-exactly against Python in the log verifier
        end
        if (wr_valid && wr_ready) begin wr_total = wr_total + 1; if (busy) writes_while_busy = writes_while_busy + 1; end
        if (done) done_count = done_count + 1;
    end

    // ---------------- timing records
    integer jt_first [0:511]; integer jt_commit [0:511]; integer jt_launch [0:511];
    integer jt_done [0:511];  integer jt_fres [0:511];   integer jt_lres [0:511];
    integer ndone = 0, nlaunch = 0;
    reg prev_busy = 0;
    always @(negedge clk) if (rst_n) begin
        if (busy && !prev_busy && nlaunch < 511) begin jt_launch[nlaunch] = cyc - 1; nlaunch = nlaunch + 1; end
        if (done && ndone < 511) begin jt_done[ndone] = cyc; ndone = ndone + 1; end
        prev_busy = busy;
    end

    // ---------------- stimulus helpers (called right after a posedge)
    task tick; begin @(posedge clk); #1; end endtask

    task idle_gap(input integer pct);
        begin
            if (pct > 0 && ($urandom % 100) < pct) repeat (1 + ($urandom % 4)) tick;
        end
    endtask

    reg acc;
    task xfer_wr(input s, input [AW-1:0] a, input [DATA_W-1:0] d);
        begin
            wr_valid = 1; wr_sel = s; wr_addr = a; wr_data = d;
            acc = 0;
            while (!acc) begin
                @(negedge clk); acc = wr_ready;
                tick;
            end
            wr_valid = 0;
        end
    endtask

    task xfer_commit;
        begin
            commit_valid = 1;
            acc = 0;
            while (!acc) begin @(negedge clk); acc = commit_ready; tick; end
            commit_valid = 0;
        end
    endtask

    // ---------------- reactive host: writer + drainer
    integer perm [0:AN+BN-1];
    integer jw, e, pi, pj, tmp;
    task write_job(input integer j);
        begin
            for (e = 0; e < AN + BN; e = e + 1) perm[e] = e;
            if (shuf) for (e = AN + BN - 1; e > 0; e = e - 1) begin
                pj = $urandom % (e + 1); tmp = perm[e]; perm[e] = perm[pj]; perm[pj] = tmp;
            end
            for (e = 0; e < AN + BN; e = e + 1) begin
                idle_gap(wstall);
                pi = perm[e];
                if (rewrite) begin
                    if (pi < AN) xfer_wr(1'b0, pi, $urandom); else xfer_wr(1'b1, pi - AN, $urandom);
                end
                if (j == 0 && e == 0) jt_first[0] = cyc;
                if (pi < AN) xfer_wr(1'b0, pi, VA[j*AN + pi][DATA_W-1:0]);
                else         xfer_wr(1'b1, pi - AN, VB[j*BN + (pi - AN)][DATA_W-1:0]);
                if (e == 0) jt_first[j] = cyc;
            end
            idle_gap(cstall);
            xfer_commit;
            jt_commit[j] = cyc - 1;
        end
    endtask

    integer jd = 0, ridx = 0;
    reg signed [63:0] gotr;
    reg drain_on = 0;
    task drain_loop;
        begin
            while (jd < njobs) begin
                res_ready = (($urandom % 100) >= rstall);
                @(negedge clk);
                if (res_valid && res_ready) begin
                    if (ridx == 0) jt_fres[jd] = cyc;
                    gotr = $signed(res_data);
                    if (res_index !== ridx) err("res_index out of order");
                    if (gotr !== VC[jd*MN + ridx]) begin
                        err("C element != Python reference");
                        if (errors <= 30) $display("    job %0d C[%0d] got %0d expected %0d", jd, ridx, gotr, VC[jd*MN + ridx]);
                    end
                    if (res_last !== (ridx == MN-1)) err("res_last mismatch");
                    if (ridx == MN-1) begin jt_lres[jd] = cyc; ridx = 0; jd = jd + 1; end
                    else ridx = ridx + 1;
                end
                tick;
            end
            res_ready = 0;
        end
    endtask

    task do_reset(input integer cycles);
        begin
            rst_n = 0; wr_valid = 0; commit_valid = 0; res_ready = 0; err_clr = 0;
            repeat (cycles) tick;
            rst_n = 1;
        end
    endtask

    // ---------------- scenarios
    task expect_flags(input [2:0] want, input [8*40-1:0] what);
        begin
            @(negedge clk);
            if (err_flags !== want) begin ctx = what; err("err_flags mismatch"); if (errors <= 30) $display("    got %b want %b", err_flags, want); end
            tick;   // return to the post-posedge phase used by every other stimulus task
        end
    endtask

    task write_matrix_plain(input integer j, input integer skipA, input integer skipB);
        integer q;
        begin
            for (q = 0; q < AN; q = q + 1) if (q != skipA) xfer_wr(1'b0, q, VA[j*AN + q][DATA_W-1:0]);
            for (q = 0; q < BN; q = q + 1) if (q != skipB) xfer_wr(1'b1, q, VB[j*BN + q][DATA_W-1:0]);
        end
    endtask

    task drain_expect(input integer j, input [8*40-1:0] what);
        integer q, g;
        reg signed [63:0] gv;
        begin
            ctx = what;
            q = 0; g = 0;
            while (q < MN && g < 2000) begin
                res_ready = 1;
                @(negedge clk);
                if (res_valid) begin
                    gv = $signed(res_data);
                    if (gv !== VC[j*MN + q]) err("C element != Python reference");
                    q = q + 1;
                end
                tick; g = g + 1;
            end
            res_ready = 0;
            if (q != MN) err("result stream incomplete");
        end
    endtask

    integer g2, seen_full;
    task scenario_errors;
        begin
            // E1: out-of-range address (only encodable when the address space is not a power of two)
            ctx = "E1 bad addr";
            if (AN < (1 << AW)) begin
                do_reset(2); tick;
                xfer_wr(1'b0, AN, 8'h55);            // first out-of-range A address
                expect_flags(3'b001, "E1 flag");
                err_clr = 1; tick; err_clr = 0; expect_flags(3'b000, "E1 clear");
                // the dropped write must not have marked anything complete
                write_matrix_plain(0, -1, -1);
                xfer_commit; tick;
                drain_expect(0, "E1 job still exact");
            end else $display("  (E1 skipped: address space has no out-of-range code for this geometry)");

            // E2: incomplete commit is rejected, data kept, job runs after completion
            ctx = "E2 incomplete";
            do_reset(2); tick;
            write_matrix_plain(1 % nvec, -1, BN - 1);   // last B element missing
            xfer_commit;
            expect_flags(3'b010, "E2 flag");
            tick; tick;
            if (jobs_queued !== 0 || busy) err("incomplete commit queued a job");
            xfer_wr(1'b1, BN - 1, VB[(1 % nvec)*BN + BN - 1][DATA_W-1:0]);
            xfer_commit;
            drain_expect(1 % nvec, "E2 job exact after completion");
            expect_flags(3'b010, "E2 flag sticky");
            err_clr = 1; tick; err_clr = 0; expect_flags(3'b000, "E2 clear");

            // E2b: after a successful commit the fill mask must be empty again
            ctx = "E2b stale mask";
            do_reset(2); tick;
            write_matrix_plain(0, -1, -1); xfer_commit;
            write_matrix_plain(1 % nvec, 0, -1);        // A[0] of the next job missing
            xfer_commit;
            expect_flags(3'b010, "E2b flag");
            drain_expect(0, "E2b job0 exact");
            err_clr = 1; tick; err_clr = 0;
            xfer_wr(1'b0, 0, VA[(1 % nvec)*AN][DATA_W-1:0]);
            xfer_commit;
            drain_expect(1 % nvec, "E2b job1 exact after completion");

            // E3: backpressure: no draining, two committed jobs, host stalled, data intact
            ctx = "E3 backpressure";
            do_reset(2); tick;
            res_ready = 0;
            write_matrix_plain(0, -1, -1); xfer_commit;                 // job 0 -> runs; results stay undrained
            if (NUM_BANKS == 2) begin
                write_matrix_plain(1 % nvec, -1, -1); xfer_commit;     // job 1 -> finished bank freed, waits for drain
                write_matrix_plain(2 % nvec, -1, -1); xfer_commit;     // job 2 -> second bank committed: no free bank
                g2 = 0; seen_full = 0;
                wr_valid = 1; wr_sel = 0; wr_addr = 0; wr_data = 8'h7f;
                while (g2 < 60) begin
                    @(negedge clk);
                    if (jobs_queued == 2 && !wr_ready && !commit_ready) seen_full = 1;
                    if (wr_ready) err("write accepted while both banks committed");
                    tick; g2 = g2 + 1;
                end
                wr_valid = 0;
                if (!seen_full) err("never observed full state");
                if (busy) err("engine launched job 1 before results drained");
                drain_expect(0, "E3 job0 exact");
                drain_expect(1 % nvec, "E3 job1 exact");
                drain_expect(2 % nvec, "E3 job2 exact");
            end else begin
                g2 = 0; seen_full = 0;
                wr_valid = 1; wr_sel = 0; wr_addr = 0; wr_data = 8'h7f;
                while (g2 < 40) begin @(negedge clk); if (wr_ready && jobs_queued != 0) err("write accepted into the bank in use (single bank)"); tick; g2 = g2 + 1; end
                wr_valid = 0;
                drain_expect(0, "E3 single-bank job exact");
            end

            // E4: write and commit asserted together: write waits (wr_ready low), nothing corrupts
            ctx = "E4 write+commit";
            do_reset(2); tick;
            write_matrix_plain(0, -1, -1);
            commit_valid = 1; wr_valid = 1; wr_sel = 0; wr_addr = 0; wr_data = 8'h11;
            @(negedge clk);
            if (wr_ready) err("wr_ready high while commit_valid");
            tick; commit_valid = 0;                       // commit fired this cycle
            @(negedge clk);
            // the pending write now lands in the OTHER (free) bank or waits, never in the committed bank
            tick; wr_valid = 0;
            drain_expect(0, "E4 job exact");

            // E5: reset in the middle of loading, then a clean job
            ctx = "E5 reset mid-load";
            do_reset(2); tick;
            for (e = 0; e < AN/2; e = e + 1) xfer_wr(1'b0, e, 8'h33);
            do_reset(1); tick;
            if (jobs_queued !== 0 || busy || res_valid || err_flags !== 0) err("state not clean after reset");
            write_matrix_plain(0, -1, -1); xfer_commit;
            drain_expect(0, "E5 job exact (mask cleared by reset)");
            // premature commit right after reset must be rejected
            do_reset(1); tick;
            xfer_commit; expect_flags(3'b010, "E5 empty commit rejected");

            // E6: reset with a job running / results pending
            ctx = "E6 reset busy";
            do_reset(2); tick;
            write_matrix_plain(0, -1, -1); xfer_commit;
            repeat (4) tick;
            if (!busy) err("expected busy");
            do_reset(1); tick;
            if (jobs_queued !== 0 || busy || res_valid) err("state not clean after reset while busy");
            write_matrix_plain(1 % nvec, -1, -1); xfer_commit;
            drain_expect(1 % nvec, "E6 job exact after reset");
            // reset with results pending (undrained)
            write_matrix_plain(0, -1, -1); xfer_commit;
            g2 = 0; while (!res_valid && g2 < 400) begin tick; g2 = g2 + 1; end
            do_reset(1); tick;
            if (res_valid || jobs_queued !== 0) err("results/queue survive reset");
            write_matrix_plain(0, -1, -1); xfer_commit;
            drain_expect(0, "E6 job exact after reset with pending results");
        end
    endtask

    // ---------------- main
    integer seed_v = 1;
    integer qs = 0, qr = 0;
    initial begin
        if (!$value$plusargs("VEC=%s", vec_path)) begin $display("need +VEC"); $finish; end
        if ($value$plusargs("LOG=%s", log_path)) log_fd = $fopen(log_path, "w");
        if ($value$plusargs("OUT=%s", out_path)) out_fd = $fopen(out_path, "w");
        if ($value$plusargs("VCD=%s", vcd_path)) begin $dumpfile(vcd_path); $dumpvars(0, tb_axivex2_top); end
        if (!$value$plusargs("WSTALL=%d", wstall)) wstall = 0;
        if (!$value$plusargs("RSTALL=%d", rstall)) rstall = 0;
        if (!$value$plusargs("CSTALL=%d", cstall)) cstall = 0;
        if (!$value$plusargs("SEED=%d", seed_v)) seed_v = 1;
        r = $urandom(seed_v);
        if ($value$plusargs("QSHIFT=%d", qs)) q_shift = qs;
        if ($value$plusargs("QRELU=%d", qr)) q_relu = qr;
        shuf = $test$plusargs("SHUF"); rewrite = $test$plusargs("REWRITE"); scen = $test$plusargs("SCEN");
        read_vectors;
        if (nvec == 0) begin $display("no vectors read from %0s", vec_path); $display("TEST_RESULT: FAIL tb_axivex2_top (no vectors)"); $finish; end
        njobs = nvec;
        if ($value$plusargs("NJOBS=%d", n)) if (n < njobs) njobs = n;
        do_reset(3); tick;

        ctx = "stream";
        fork
            begin : writer
                for (jw = 0; jw < njobs; jw = jw + 1) write_job(jw);
            end
            begin : drainer
                drain_loop;
            end
        join
        repeat (4) tick;

        if (err_flags !== 3'b000) begin ctx = "stream"; err("error flag set in a clean run"); end
        if (done_count != njobs) begin ctx = "stream"; err("done pulse count != jobs"); end
        if (NUM_BANKS == 1 && writes_while_busy != 0) err("single bank: write accepted while busy");
        if (NUM_BANKS == 2 && njobs > 2 && wstall == 0 && writes_while_busy == 0) err("double buffering never overlapped load and compute");

        if (out_fd != 0) begin
            for (n = 0; n < njobs; n = n + 1)
                $fwrite(out_fd, "%0d %0d %0d %0d %0d %0d %0d\n", n, jt_first[n], jt_commit[n], jt_launch[n], jt_done[n], jt_fres[n], jt_lres[n]);
            $fwrite(out_fd, "SUMMARY jobs=%0d writes_while_busy=%0d total_cycles=%0d\n", njobs, writes_while_busy, jt_lres[njobs-1] - jt_first[0]);
        end
        if (scen) scenario_errors;

        repeat (4) tick;
        $display("tb_axivex2_top M=%0d N=%0d K=%0d PIPE=%0d BANKS=%0d: %0d jobs, %0d writes while busy, %0d errors",
                 M, N, K, PIPE, NUM_BANKS, njobs, writes_while_busy, errors);
        if (errors == 0) $display("TEST_RESULT: PASS tb_axivex2_top"); else $display("TEST_RESULT: FAIL tb_axivex2_top");
        if (log_fd != 0) $fclose(log_fd);
        if (out_fd != 0) $fclose(out_fd);
        $finish;
    end
    initial begin #40_000_000; $display("TEST_RESULT: FAIL tb_axivex2_top (watchdog)"); $finish; end
endmodule
