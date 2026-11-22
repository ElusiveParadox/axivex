#!/usr/bin/env python3
"""Phase II mutation check: inject one bug at a time into rtl/phase2, run a reduced
regression, and require that it fails. A surviving mutant means a verification gap
(or an equivalent mutant, which must be justified in EQUIVALENT)."""
import os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# (description, file under rtl/phase2, old text, new text)
MUTANTS = [
    ("PE: result_valid never raised", "axivex2_pe.v", "if (last) result_valid <= 1'b1;", "if (1'b0) result_valid <= 1'b1;"),
    ("PE: accumulator not cleared by clear_acc", "axivex2_pe.v", "if (!rst_n || clear_acc) begin", "if (!rst_n) begin"),
    ("PE: fire on A OR B valid", "axivex2_pe.v", "wire fire = a_valid_in & b_valid_in;", "wire fire = a_valid_in | b_valid_in;"),
    ("PE: last needs only A last", "axivex2_pe.v", "wire last = a_last_in  & b_last_in;", "wire last = a_last_in;"),
    ("PE: B last not forwarded", "axivex2_pe.v", "b_last_out   <= b_last_in;", "b_last_out   <= 1'b0;"),
    ("PE: B data not forwarded south", "axivex2_pe.v", "b_out        <= b_in;", "b_out        <= {DATA_W{1'b0}};"),
    ("PE: result_valid sticky", "axivex2_pe.v", "            result_valid <= 1'b0;\n            if (fire) begin", "            if (fire) begin"),
    ("sched: A window one cycle too long", "axivex2_sched.v", "wire in_win = run && (diff >= 0) && (diff < K);\n            wire [KW-1:0] k = diff[KW-1:0];\n            wire [31:0]   kx = {{(32-KW){1'b0}}, k};\n            wire [DATA_W-1:0] elem = a_mat", "wire in_win = run && (diff >= 0) && (diff <= K);\n            wire [KW-1:0] k = diff[KW-1:0];\n            wire [31:0]   kx = {{(32-KW){1'b0}}, k};\n            wire [DATA_W-1:0] elem = a_mat"),
    ("sched: A last marker on k = K-2", "axivex2_sched.v", "assign a_last_c [n] = in_win && (diff == (K-1));", "assign a_last_c [n] = in_win && (diff == (K-2));"),
    ("sched: B row stride uses M instead of N", "axivex2_sched.v", "b_mat[(kx*N + n)*DATA_W +: DATA_W]", "b_mat[(kx*M + n)*DATA_W +: DATA_W]"),
    ("sched: A row stride uses N instead of K", "axivex2_sched.v", "a_mat[(n*K + kx)*DATA_W +: DATA_W]", "a_mat[(n*N + kx)*DATA_W +: DATA_W]"),
    ("sched: no skew on A rows", "axivex2_sched.v", "wire signed [31:0] diff = tcnt - n;\n            wire in_win = run && (diff >= 0) && (diff < K);\n            wire [KW-1:0] k = diff[KW-1:0];\n            wire [31:0]   kx = {{(32-KW){1'b0}}, k};\n            wire [DATA_W-1:0] elem = a_mat", "wire signed [31:0] diff = tcnt;\n            wire in_win = run && (diff >= 0) && (diff < K);\n            wire [KW-1:0] k = diff[KW-1:0];\n            wire [31:0]   kx = {{(32-KW){1'b0}}, k};\n            wire [DATA_W-1:0] elem = a_mat"),
    ("sched: PIPE=1 leaves b_valid combinational", "axivex2_sched.v", "assign b_data = b_data_q;  assign b_valid = b_valid_q;", "assign b_data = b_data_q;  assign b_valid = b_valid_c;"),
    ("sched: PIPE=1 data not registered", "axivex2_sched.v", "assign a_data = a_data_q;  assign a_valid = a_valid_q;", "assign a_data = a_data_c;  assign a_valid = a_valid_q;"),
    ("engine: RUN length ignores PIPE", "axivex2_engine.v", "localparam LAST_CYCLE = K + M + N - 3 + PIPE;", "localparam LAST_CYCLE = K + M + N - 3;"),
    ("engine: duplicate result not detected", "axivex2_engine.v", "if (|(pe_rv & got)) result_error <= 1'b1;", ""),
    ("engine: c_valid after first result", "axivex2_engine.v", "assign c_valid = &got;", "assign c_valid = |got;"),
    ("engine: launch accepted while busy", "axivex2_engine.v", "wire start_accept = launch & ~busy;", "wire start_accept = launch;"),
    ("engine: tracker not cleared on launch", "axivex2_engine.v", "if (!rst_n || start_accept) begin", "if (!rst_n) begin"),
    ("engine: retire does not wait for all results", "axivex2_engine.v", ".all_captured_next(all_next),", ".all_captured_next(1'b1),"),
    ("top: wr_ready ignores commit_valid", "axivex2_top.v", "assign wr_ready     = ~full & ~commit_valid;", "assign wr_ready     = ~full;"),
    ("top: commit accepts incomplete bank", "axivex2_top.v", "wire commit_ok   = commit_fire &  complete;", "wire commit_ok   = commit_fire;"),
    ("top: launch ignores undrained results", "axivex2_top.v", "wire launch = (count != 2'd0) & ~launched & ~out_pending & eng_ready;", "wire launch = (count != 2'd0) & ~launched & eng_ready;"),
    ("top: fill-bank mask not cleared at commit", "axivex2_top.v", "            if (commit_ok) begin\n                a_wr <= {AN{1'b0}};\n                b_wr <= {BN{1'b0}};\n            end", ""),
    ("top: tail bank never toggles", "axivex2_top.v", "if (commit_ok && NUM_BANKS == 2) tail <= ~tail;", ""),
    ("top: head bank never toggles", "axivex2_top.v", "if (NUM_BANKS == 2) head <= ~head;", ""),
    ("top: bank released at commit, not at done", "axivex2_top.v", "count <= count + {1'b0, commit_ok} - {1'b0, eng_done};", "count <= count + {1'b0, commit_ok} - {1'b0, launch};"),
    ("top: out-of-range address accepted", "axivex2_top.v", "wire addr_ok = wr_sel ? (wr_addr32 < BN) : (wr_addr32 < AN);", "wire addr_ok = 1'b1;"),
    ("top: err_clr ignored", "axivex2_top.v", "if (!rst_n || err_clr) begin\n            e_addr", "if (!rst_n) begin\n            e_addr"),
    ("top: result pointer not reset at job done", "axivex2_top.v", "                out_pending <= 1'b1;\n                ptr <= {RW{1'b0}};", "                out_pending <= 1'b1;"),
    ("top: res_last off by one", "axivex2_top.v", "assign res_last  = (ptr32 == MN-1);", "assign res_last  = (ptr32 == MN);"),
    ("top: result data index shifted", "axivex2_top.v", "assign res_data  = c_flat[ptr32*ACC_W +: ACC_W];", "assign res_data  = c_flat[((ptr32 + 1) % MN)*ACC_W +: ACC_W];"),
    ("top: single-bank mode lets host write while busy", "axivex2_top.v", "wire full = (count == NB2);", "wire full = (count == 2'd2);"),
    ("top: B writes land in the A store", "axivex2_top.v", "b_store[(fill_bank*BN + wr_addr32)*DATA_W +: DATA_W] <= wr_data;", "b_store[(fill_bank*BN + 0)*DATA_W +: DATA_W] <= wr_data;"),
    ("quant: no rounding constant", "axivex2_quant.v", "(one << (shift - 1'b1))", "{(IN_W+1){1'b0}}"),
    ("quant: no saturation", "axivex2_quant.v", "assign y = (rel > MAXV_W) ? MAXV_W[OUT_W-1:0] :\n               (rel < MINV_W) ? MINV_W[OUT_W-1:0] : rel[OUT_W-1:0];", "assign y = rel[OUT_W-1:0];"),
    ("quant: ReLU ignored", "axivex2_quant.v", "wire signed [IN_W:0] rel = (relu && shf < 0)", "wire signed [IN_W:0] rel = (1'b0 && shf < 0)"),
    ("quant: logical instead of arithmetic shift", "axivex2_quant.v", "wire signed [IN_W:0] sar = sum >>> shift;", "wire signed [IN_W:0] sar = sum >> shift;"),
    ("quant: shift >= IN_W not handled", "axivex2_quant.v", "wire                 big  = (sh32 >= IN_W);", "wire                 big  = 1'b0;"),
    ("baseline: result stored one MAC early", "baseline_single_mac.v", "c_reg[(ci32*N + cj32)*ACC_W +: ACC_W] <= acc_next;", "c_reg[(ci32*N + cj32)*ACC_W +: ACC_W] <= acc;"),
    ("baseline: accumulator not cleared between elements", "baseline_single_mac.v", "                        acc <= {ACC_W{1'b0}};\n                        ck  <= 0;", "                        ck  <= 0;"),
    ("baseline: B index uses wrong stride", "baseline_single_mac.v", "b_mat[(ck32*N + cj32)*DATA_W +: DATA_W]", "b_mat[(ck32*M + cj32)*DATA_W +: DATA_W]"),
]

# mutants that cannot change observable behaviour of the verified configurations (must be justified)
EQUIVALENT = {
    "top: result pointer not reset at job done":
        "ptr is already 0 whenever a job completes: launch is gated on out_pending=0, and out_pending only "
        "clears on the last drain transfer, which also resets ptr (and reset clears both). The reset at done is "
        "a defensive duplicate; removing it cannot change any reachable behaviour.",
}

def sh(cmd, cwd, timeout=900):
    try:
        r = subprocess.run(cmd, shell=True, cwd=cwd, capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        return 124, "timeout"

SUITE = [
    ("pe unit tests",      "bash scripts/run_p2_pe.sh"),
    ("engine 3x3x3 D4 PIPE1", "bash scripts/run_p2_engine.sh 3 3 3 4 10 1"),
    ("engine 2x3x5 PIPE0", "bash scripts/run_p2_engine.sh 2 3 5 8 32 0"),
    ("engine 5x2x3 PIPE1", "bash scripts/run_p2_engine.sh 5 2 3 8 32 1"),
    ("engine 4x4x4 PIPE0", "bash scripts/run_p2_engine.sh 4 4 4 8 32 0"),
    ("top 3x3x3 2 banks",  "ONLY='5' bash scripts/run_p2_top.sh"),
    ("top 4x4x4 1 bank",   "ONLY='3' bash scripts/run_p2_top.sh"),
    ("top 2x3x5 PIPE1",    "ONLY='6' bash scripts/run_p2_top.sh"),
    ("baseline 2x3x5",     "BASE_CFG='2 3 5 8 32 0' bash scripts/run_p2_baseline.sh"),
    ("quant",              "bash scripts/run_p2_quant.sh"),
    ("lint negative: ACC_W too small must FAIL lint", None),
]

def run_suite(d):
    for name, cmd in SUITE:
        if cmd is None:
            continue
        rc, out = sh(cmd, d)
        if rc != 0:
            return name, out
    return None, ""

def main():
    only = sys.argv[1:]
    survivors, equiv = [], []
    t0 = time.time()
    for idx, (desc, fname, old, new) in enumerate(MUTANTS):
        if only and not any(o in desc for o in only):
            continue
        with tempfile.TemporaryDirectory() as d:
            for sub in ("rtl", "tb", "reference", "scripts"):
                shutil.copytree(os.path.join(ROOT, sub), os.path.join(d, sub),
                                ignore=shutil.ignore_patterns("fixtures", "__pycache__", "*.out"))
            p = os.path.join(d, "rtl", "phase2", fname)
            s = open(p).read()
            if old not in s:
                print(f"[SETUP-ERROR] {desc}: pattern not found in {fname}")
                survivors.append(desc + " (pattern not found)")
                continue
            open(p, "w").write(s.replace(old, new, 1))
            where, _ = run_suite(d)
            if where:
                print(f"[KILLED  ] {desc}   (by: {where})", flush=True)
            elif desc in EQUIVALENT:
                print(f"[EQUIV   ] {desc}"); equiv.append(desc)
            else:
                print(f"[SURVIVED] {desc}", flush=True); survivors.append(desc)
    total = len([m for m in MUTANTS if not only or any(o in m[0] for o in only)])
    print(f"\n{total - len(survivors) - len(equiv)}/{total - len(equiv)} non-equivalent mutants killed; "
          f"{len(equiv)} equivalent; {time.time()-t0:.0f}s")
    for e in equiv:
        print(f"  equivalent: {e}\n    reason: {EQUIVALENT[e]}")
    sys.exit(1 if survivors else 0)

if __name__ == "__main__":
    main()
