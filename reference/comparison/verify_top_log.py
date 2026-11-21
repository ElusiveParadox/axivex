#!/usr/bin/env python3
"""Independent transaction-level check of an axivex2_top per-cycle log.

  verify_top_log.py --cfg M N K DATA_W ACC_W BANKS --log LOG [--out-bits 8 --sh-w 5 --quant 1]

The checker never looks inside the RTL. From the logged ports it rebuilds, per the
documented interface contract:
  * which writes were accepted (wr_valid & wr_ready) and which address codes are in range
  * which commits were accepted, and whether the bank was complete
  * the expected C = A x B of every completed commit (textbook matmul)
  * the result stream: every res_valid & res_ready transfer, in order
and verifies: C values and ordering, res_last/res_index, at most BANKS queued jobs,
no stream activity while busy, res_q == Python requantisation of res_data,
and that jobs_queued tracks (accepted commits - done pulses). Reset clears everything.
Exit code non-zero on any problem.
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import p2_model as pm  # noqa: E402


def parse(path):
    rows = []
    with open(path) as f:
        for line in f:
            if "|" not in line:
                continue
            a, b = line.split("|")
            i = [int(x) for x in a.split()]
            o = [int(x) for x in b.split()]
            rows.append(dict(
                rst_n=i[0], wr_valid=i[1], wr_sel=i[2], wr_addr=i[3], wr_data=i[4], commit_valid=i[5],
                res_ready=i[6], err_clr=i[7], q_shift=i[8], q_relu=i[9],
                wr_ready=o[0], commit_ready=o[1], res_valid=o[2], res_index=o[3], res_last=o[4],
                res_data=o[5], res_q=o[6], busy=o[7], done=o[8], jobs_queued=o[9], err_flags=o[10]))
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cfg", nargs=6, type=int, required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--out-bits", type=int, default=8)
    ap.add_argument("--quant", type=int, default=1)
    a = ap.parse_args()
    m, n, k, dw, acc, banks = a.cfg
    an, bn, mn = m * k, k * n, m * n
    rows = parse(a.log)
    bad = 0

    def fail(c, msg):
        nonlocal bad
        bad += 1
        if bad <= 20:
            print(f"  VERIFY ERROR @cycle {c}: {msg}")

    fillA, fillB = {}, {}
    queue = []            # expected C (flat) of committed, not yet drained jobs
    committed = 0
    ridx = 0
    groups = 0
    exp_count = 0         # jobs_queued = accepted commits - done pulses, one registered cycle late
    for c, r in enumerate(rows):
        if not r["rst_n"]:
            fillA.clear(); fillB.clear(); queue.clear()
            committed = ridx = 0
            exp_count = 0
            continue
        if r["jobs_queued"] != exp_count:
            fail(c, f"jobs_queued {r['jobs_queued']} != accepted commits - done pulses = {exp_count}")
        ok_commit = False
        # accepted write
        if r["wr_valid"] and r["wr_ready"]:
            if r["wr_sel"] == 0 and r["wr_addr"] < an:
                fillA[r["wr_addr"]] = r["wr_data"]
            elif r["wr_sel"] == 1 and r["wr_addr"] < bn:
                fillB[r["wr_addr"]] = r["wr_data"]
        if r["commit_valid"] and r["wr_ready"]:
            fail(c, "wr_ready high while commit_valid")
        # accepted commit
        if r["commit_valid"] and r["commit_ready"]:
            if len(fillA) == an and len(fillB) == bn:
                A = pm.mat([fillA[x] for x in range(an)], m, k)
                B = pm.mat([fillB[x] for x in range(bn)], k, n)
                queue.append(pm.flat(pm.matmul_ref(A, B)))
                committed += 1
                ok_commit = True
                fillA.clear(); fillB.clear()
        # result stream
        if r["res_valid"]:
            if r["busy"]:
                fail(c, "result stream valid while busy")
            if not queue:
                fail(c, "res_valid with no completed job")
            else:
                if r["res_index"] != ridx:
                    fail(c, f"res_index {r['res_index']} != expected {ridx}")
                if r["res_last"] != (1 if ridx == mn - 1 else 0):
                    fail(c, "res_last wrong")
                if r["res_data"] != queue[0][ridx]:
                    fail(c, f"C[{ridx}] = {r['res_data']} expected {queue[0][ridx]} (job {groups})")
            if a.quant and r["res_q"] != pm.requant(r["res_data"], r["q_shift"], r["q_relu"], a.out_bits):
                fail(c, f"res_q {r['res_q']} != requant({r['res_data']}, {r['q_shift']}, {r['q_relu']})")
            if r["res_ready"] and queue:
                if ridx == mn - 1:
                    queue.pop(0)
                    ridx = 0
                    groups += 1
                else:
                    ridx += 1
        if r["jobs_queued"] > banks:
            fail(c, "jobs_queued exceeds banks")
        exp_count += (1 if ok_commit else 0) - (1 if r["done"] else 0)
    # Final consistency: every drained group matched in order; report leftovers
    print(f"  top-log check: {len(rows)} cycles, {committed} commits since last reset, {groups} result groups drained "
          f"(total), {bad} problems")
    print("  VERIFY_RESULT:", "PASS" if bad == 0 else "FAIL")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
