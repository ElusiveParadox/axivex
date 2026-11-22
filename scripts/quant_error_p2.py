#!/usr/bin/env python3
"""Numerical behaviour of the Phase II requantiser on realistic INT8 x INT8 -> INT32 products (Python reference only).

For random INT8 4x4x4 products, requantise to INT8 with each shift 0..15 and report: fraction of outputs that saturate and,
for the non-saturated ones, the maximum and RMS error against the exact real value x / 2^shift (in output LSBs).
Round-half-up bounds the non-saturated error by 0.5 LSB; the script asserts that bound.
Writes reports/benchmarks/p2_quant_error.md.
"""
import math, os, random, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "reference"))
import p2_model as pm

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
rng = random.Random(20261121)
xs = []
for _ in range(4000):
    A = [[rng.randint(-128, 127) for _ in range(4)] for _ in range(4)]
    B = [[rng.randint(-128, 127) for _ in range(4)] for _ in range(4)]
    xs += pm.flat(pm.matmul_ref(A, B))
lines = ["# AXIVEX Phase II - requantiser numerical error (Python reference model, not RTL timing)\n",
         f"Data: {len(xs)} products from random INT8 4x4x4 matrices (seed 20261121), exact range {min(xs)}..{max(xs)}. "
         "Round-half-up, no ReLU, output INT8. Error = quantised - x/2^shift for non-saturated outputs, in output LSBs.\n",
         "| shift | saturated | max abs error (LSB) | RMS error (LSB) |", "|---|---|---|---|"]
for s in range(16):
    err, sat = [], 0
    for x in xs:
        q = pm.requant(x, s, False, 8)
        if q in (127, -128) and abs(x / 2 ** s) > 127.5:
            sat += 1
            continue
        err.append(q - x / 2 ** s)
    mx = max(abs(e) for e in err) if err else float("nan")
    assert not err or mx <= 0.5 + 1e-9, (s, mx)
    rms = math.sqrt(sum(e * e for e in err) / len(err)) if err else float("nan")
    lines.append(f"| {s} | {100*sat/len(xs):.1f}% | {mx:.3f} | {rms:.3f} |")
lines.append("\nReading: shifts below ~8 saturate most outputs for full-range INT8 data; the shift must be chosen from the data range. "
             "Where an output does not saturate the error never exceeds 0.5 LSB (asserted). Quantisation is a separate, optional view: `res_data` is always the exact accumulator value.")
open(os.path.join(ROOT, "reports/benchmarks/p2_quant_error.md"), "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
