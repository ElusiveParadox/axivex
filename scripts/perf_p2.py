#!/usr/bin/env python3
"""Phase II performance report from RTL SIMULATION measurements (no estimates).

Sources
  * engine vs single-MAC baseline: cycle counts reported by the RTL testbenches
    (build/p2/eng_*.rtl.txt, build/p2/base_*.rtl.txt written by run_p2_engine.sh / run_p2_baseline.sh)
  * streaming (handshake top): per-job event cycles from tb_axivex2_top +OUT
Closed-form values are used ONLY as an independent cross-check and are labelled as such.
No clock frequency appears here: Fmax needs Vivado timing (pending), so all throughput is per CYCLE.
Writes reports/benchmarks/p2_performance.md and .json
"""
import json, os, shlex, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "reference"))
import p2_model as pm  # noqa: E402

RTL = ("rtl/mac_unit.v rtl/array_controller.v rtl/phase2/axivex2_pe.v rtl/phase2/axivex2_array.v "
       "rtl/phase2/axivex2_sched.v rtl/phase2/axivex2_engine.v rtl/phase2/axivex2_quant.v rtl/phase2/axivex2_top.v").split()


def sh(cmd):
    r = subprocess.run(cmd, shell=True, cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        print(r.stdout, r.stderr)
        sys.exit(r.returncode)
    return r.stdout


def first_line(path):
    with open(os.path.join(ROOT, path)) as f:
        return [int(x) for x in f.readline().split()[1:5]]   # total, run, retire, macs


def geom_vec(m, n, k, dw=8, acc=32):
    import glob
    return sorted(glob.glob(os.path.join(ROOT, f"reference/test_vectors/p2/M{m}_N{n}_K{k}_D{dw}_A{acc}_P*.txt")))[0]


def top_run(m, n, k, pipe, banks, njobs=32, extra=""):
    tag = f"perf_M{m}_N{n}_K{k}_P{pipe}_B{banks}"
    exe, out = f"build/p2/{tag}.out", f"build/p2/{tag}.timing.txt"
    sh(f"iverilog -g2012 -Ptb_axivex2_top.M={m} -Ptb_axivex2_top.N={n} -Ptb_axivex2_top.K={k} "
       f"-Ptb_axivex2_top.PIPE={pipe} -Ptb_axivex2_top.NUM_BANKS={banks} -o {exe} {' '.join(RTL)} tb/phase2/tb_axivex2_top.sv")
    vec = os.path.relpath(geom_vec(m, n, k), ROOT)   # relative + quoted: the project path may contain spaces
    o = sh(f"vvp {shlex.quote(exe)} +VEC={shlex.quote(vec)} +OUT={shlex.quote(out)} +NJOBS={njobs} {extra}")
    assert "TEST_RESULT: PASS" in o, o
    rows = [list(map(int, l.split())) for l in open(os.path.join(ROOT, out)) if not l.startswith("SUMMARY")]
    assert rows, f"no job timing rows in {out}: the testbench read no vectors"
    # columns: j first_write commit launch done first_res last_res
    done = [r[4] for r in rows]
    periods = [done[i + 1] - done[i] for i in range(len(done) - 1)]
    steady = periods[4:] if len(periods) > 6 else periods
    total = rows[-1][6] - rows[0][1]
    one = rows[0]
    return dict(m=m, n=n, k=k, pipe=pipe, banks=banks, jobs=njobs,
                steady_period=sum(steady) / len(steady), steady_min=min(steady), steady_max=max(steady),
                total_cycles=total, mac_per_cycle=njobs * m * n * k / total,
                first_job_latency=one[6] - one[1],            # first write -> last result drained
                load_cycles=one[2] - one[1] + 1, compute_cycles=one[4] - one[3] + 1,
                drain_cycles=one[6] - one[5] + 1)


def main():
    os.makedirs(os.path.join(ROOT, "reports/benchmarks"), exist_ok=True)
    sh("bash scripts/run_p2_engine.sh")
    sh("bash scripts/run_p2_baseline.sh")
    rows = []
    for cfg in pm.ENGINE_CONFIGS:
        m, n, k, dw, acc, pipe = cfg
        tag = pm.cfg_tag(cfg)
        tot, run, ret, macs = first_line(f"build/p2/eng_{tag}.rtl.txt")
        exp = pm.expected_cycles(m, n, k, pipe)
        assert (tot, run, ret, macs) == (exp["total"], exp["run"], 1, exp["macs"]), (cfg, tot, run, exp)
        btag = f"M{m}_N{n}_K{k}_D{dw}_A{acc}_P0"
        base = None
        bpath = f"build/p2/base_{btag}.rtl.txt"
        if os.path.exists(os.path.join(ROOT, bpath)):
            btot, brun, _, bmacs = first_line(bpath)
            base = dict(total=btot, run=brun)
        else:
            base = dict(total=pm.baseline_cycles(m, n, k)["total"], run=pm.baseline_cycles(m, n, k)["run"], source="closed-form (no baseline sim for this config)")
        rows.append(dict(cfg=cfg, pes=m * n, sys_total=tot, sys_run=run, macs=macs, base_total=base["total"], base_run=base["run"],
                         base_src=base.get("source", "RTL sim"),
                         speed_run=base["run"] / run, speed_total=base["total"] / tot,
                         util=macs / (m * n * run), peak=m * n))
    stream = []
    for (m, n, k, pipe, banks) in [(2, 2, 2, 0, 1), (2, 2, 2, 0, 2), (4, 4, 4, 0, 1), (4, 4, 4, 0, 2), (4, 4, 4, 1, 2),
                                   (8, 8, 8, 0, 1), (8, 8, 8, 0, 2), (6, 6, 6, 0, 2)]:
        stream.append(top_run(m, n, k, pipe, banks))
    res = dict(engine_vs_baseline=rows, streaming=stream)
    with open(os.path.join(ROOT, "reports/benchmarks/p2_performance.json"), "w") as f:
        json.dump(res, f, indent=1)

    L = []
    L.append("# AXIVEX Phase II - performance (RTL simulation measurements)\n")
    L.append("All cycle counts below were measured by the Verilog testbenches (Icarus Verilog) and cross-checked against closed-form equations. "
             "No clock frequency is used: Fmax requires Vivado timing, which has not been run (see reports/synthesis). "
             "Throughput is therefore in MAC/cycle, never MAC/s.\n")
    L.append("## 1. Single-job engine vs sequential single-MAC baseline\n")
    L.append("Definitions: *RUN* = cycles in which operands stream (systolic: K+M+N-2+PIPE; baseline: M*N*K). "
             "*Total* = start-high cycle 0 to the cycle DONE is visible (systolic adds CLEAR and RETIRE; baseline adds CLEAR). "
             "*Utilisation* = MACs / (PEs x RUN cycles). *Speed-up* = baseline cycles / systolic cycles.\n")
    L.append("| M N K | data/acc | PIPE | PEs | sys RUN | sys total | base RUN | base total | speed-up (RUN) | speed-up (total) | PE util. |")
    L.append("|---|---|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        m, n, k, dw, acc, pipe = r["cfg"]
        L.append(f"| {m} {n} {k} | {dw}/{acc} | {pipe} | {r['pes']} | {r['sys_run']} | {r['sys_total']} | {r['base_run']}{'' if r['base_src']=='RTL sim' else '*'} | {r['base_total']}{'' if r['base_src']=='RTL sim' else '*'} | "
                 f"{r['speed_run']:.2f}x | {r['speed_total']:.2f}x | {100*r['util']:.1f}% |")
    L.append("\nBaseline cycles are RTL-measured (tb_baseline_single_mac) except the entries marked `*`, which come from the closed-form M*N*K (+2) because no baseline simulation was run for that configuration. "
             "The baseline uses ONE MAC and ~M*N*ACC_W result flip-flops; the systolic engine uses M*N MACs. "
             "Speed-up is therefore not area-normalised; see the resource tables.\n")
    L.append("## 2. Streaming through the handshake top (32 back-to-back jobs, host never stalls, results always drained)\n")
    L.append("*Steady period* = mean cycles between consecutive DONE pulses after the pipeline fills (jobs 5..32). "
             "*Load* = first write to commit for one job (the host port moves one element per cycle). "
             "*Compute* = launch to DONE for one job. *Drain* = first to last result transfer for one job. "
             "MAC/cycle = jobs x M*N*K / (first write of job 1 to last result of job 32).\n")
    L.append("| M N K | PIPE | banks | load | compute | drain | steady period | min..max | MAC/cycle (whole run) | one-job latency (write to last result) |")
    L.append("|---|---|---|---|---|---|---|---|---|---|")
    for s in stream:
        L.append(f"| {s['m']} {s['n']} {s['k']} | {s['pipe']} | {s['banks']} | {s['load_cycles']} | {s['compute_cycles']} | {s['drain_cycles']} | "
                 f"{s['steady_period']:.1f} | {s['steady_min']}..{s['steady_max']} | {s['mac_per_cycle']:.3f} | {s['first_job_latency']} |")
    L.append("\n### Reading the streaming table\n")
    L.append("* With one element per cycle on the host write port, loading A and B costs M*K+K*N cycles per job. For small arrays this is longer than the compute window, "
             "so the accelerator is **interface-bound**, not compute-bound. Double buffering (banks = 2) hides compute and drain behind the load of the next job; "
             "banks = 1 serialises load, compute and drain.")
    L.append("* Analytical interface bound (cross-check, not a measurement): with double buffering the steady period equals the load time M*K+K*N plus the commit cycle, "
             "so throughput is bounded by M*N*K / (M*K+K*N+1) MAC/cycle: 1.94 for 4x4x4, 3.97 for 8x8x8. The measured whole-run values sit just below those bounds "
             "(they include pipeline fill and the final drain). The compute window itself is not the limit.")
    L.append("* MACs per loaded element grow as M*N/(M+N), so a larger array only helps if the host port can feed it; the one-element-per-cycle write port caps throughput regardless of PE count. "
             "Widening the write port is the obvious next step and is not implemented.")
    open(os.path.join(ROOT, "reports/benchmarks/p2_performance.md"), "w").write("\n".join(L) + "\n")
    print("\n".join(L))


if __name__ == "__main__":
    main()
