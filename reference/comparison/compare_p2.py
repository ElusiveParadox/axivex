#!/usr/bin/env python3
"""Compare Phase II RTL testbench output with the independent Python model.

  compare_p2.py engine   --cfg M N K DW ACC PIPE --vec V --rtl R [--trace T]
  compare_p2.py baseline --cfg M N K DW ACC 0    --vec V --rtl R

Checks, all from closed-form equations (never from RTL logic):
  * every C element equals the Python reference
  * engine:   total = K+M+N+1+PIPE, RUN = K+M+N-2+PIPE, RETIRE = 1, MACs = M*N*K
  * baseline: total = M*N*K+2, RUN = M*N*K, MACs = M*N*K
  * --trace: FSM sequence, MAC events at t = i+j+k+PIPE with A[i][k], B[k][j],
    one result pulse per PE one cycle after its last MAC, final acc = C[i][j]
Exit code is non-zero on any mismatch.
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import p2_model as pm  # noqa: E402


def read_results(path):
    res = {}
    with open(path) as f:
        for line in f:
            t = line.split()
            if t:
                res.setdefault(t[0], []).append([int(x) for x in t[1:]])
    return res


def check_results(kind, cfg, vec_path, rtl_path):
    m, n, k, dw, acc, pipe = cfg
    vecs = pm.read_vectors(vec_path, m, n, k)
    res = read_results(rtl_path)
    exp = pm.expected_cycles(m, n, k, pipe) if kind == "engine" else pm.baseline_cycles(m, n, k)
    used, bad = {}, 0
    for name, A, B, C in vecs:
        idx = used.get(name, 0)
        used[name] = idx + 1
        if name not in res or idx >= len(res[name]):
            print(f"MISSING result for {name}")
            bad += 1
            continue
        v = res[name][idx]
        lat, run, ret, macs, got = v[0], v[1], v[2], v[3], v[4:]
        if got != pm.flat(pm.matmul_ref(A, B)):
            bad += 1
            print(f"MISMATCH {name}: got {got}")
        want = (exp["total"], exp["run"], macs) if kind == "baseline" else (exp["total"], exp["run"], exp["macs"])
        have = (lat, run, macs)
        if have != want:
            bad += 1
            print(f"CYCLE MISMATCH {name}: total/run/macs = {have} expected {want}")
        if kind == "engine" and ret != 1:
            bad += 1
            print(f"CYCLE MISMATCH {name}: retire = {ret}")
    print(f"  result check {pm.cfg_tag(cfg)} [{kind}]: {len(vecs)} jobs, {bad} problems")
    return bad


def read_trace(path, mn):
    tr = {}
    with open(path) as f:
        for line in f:
            t = line.split()
            if not t:
                continue
            nums = [int(x) for x in t[1:]]
            c, st, cnt, busy, done, cv = nums[:6]
            pes = [nums[6 + 7 * p: 6 + 7 * (p + 1)] for p in range(mn)]
            tr.setdefault(t[0], []).append(dict(c=c, st=st, cnt=cnt, busy=busy, done=done, cv=cv, pes=pes))
    return tr


def check_trace(cfg, vec_path, trace_path):
    m, n, k, dw, acc, pipe = cfg
    vecs = {nm: (A, B, C) for nm, A, B, C in pm.read_vectors(vec_path, m, n, k)}
    tr = read_trace(trace_path, m * n)
    run_len = k + m + n - 2 + pipe
    bad = 0
    for name, rows in tr.items():
        A, B, C = vecs[name]
        states = [r["st"] for r in rows]
        exp_states = [1] + [2] * run_len + [3, 4]
        if states != exp_states:
            print(f"{name}: FSM sequence {states} != {exp_states}")
            bad += 1
            continue
        for i in range(m):
            for j in range(n):
                p = i * n + j
                fires = [(r["cnt"], r["pes"][p][0], r["pes"][p][1], r["pes"][p][4])
                         for r in rows if r["pes"][p][2] and r["pes"][p][3]]
                exp_f = [(i + j + kk + pipe, A[i][kk], B[kk][j], 1 if kk == k - 1 else 0) for kk in range(k)]
                if fires != exp_f:
                    print(f"{name}: PE({i},{j}) MAC events {fires} != {exp_f}")
                    bad += 1
                pulses = [r["c"] for r in rows if r["pes"][p][6]]
                exp_pulse = [(k - 1 + i + j + pipe) + 2 + 1]
                if pulses != exp_pulse:
                    print(f"{name}: PE({i},{j}) result pulses at {pulses} != {exp_pulse}")
                    bad += 1
                if rows[-1]["pes"][p][5] != C[i][j]:
                    print(f"{name}: PE({i},{j}) final acc {rows[-1]['pes'][p][5]} != {C[i][j]}")
                    bad += 1
        act = [sum(1 for pe in r["pes"] if pe[2] and pe[3]) for r in rows if r["st"] == 2]
        exp_act = [sum(1 for i in range(m) for j in range(n) if 0 <= t - i - j - pipe < k) for t in range(run_len)]
        if act != exp_act:
            print(f"{name}: active PEs {act} != {exp_act}")
            bad += 1
    print(f"  trace check  {pm.cfg_tag(cfg)}: {len(tr)} traced jobs, {bad} problems")
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("kind", choices=["engine", "baseline"])
    ap.add_argument("--cfg", nargs=6, type=int, required=True)
    ap.add_argument("--vec", required=True)
    ap.add_argument("--rtl", required=True)
    ap.add_argument("--trace")
    a = ap.parse_args()
    cfg = tuple(a.cfg)
    bad = check_results(a.kind, cfg, a.vec, a.rtl)
    if a.trace:
        bad += check_trace(cfg, a.vec, a.trace)
    print("  COMPARE_RESULT:", "PASS" if bad == 0 else "FAIL")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
