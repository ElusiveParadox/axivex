#!/usr/bin/env python3
"""Render reports/utilization/p2_yosys_sweep.json as Markdown (reports/utilization/p2_yosys_sweep.md).

Device capacities are the XC7A35T figures from AMD/Xilinx DS180 (20,800 LUT, 41,600 FF, 90 DSP48E1, 50 RAMB36,
106 user I/O in the CPG236 package). They are quoted for context only; the numbers in the table are YOSYS results.
"""
import json, os
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAP = dict(lut=20800, ff=41600, dsp=90, bram=50, io=106)

d = json.load(open(os.path.join(ROOT, "reports/utilization/p2_yosys_sweep.json")))
L = ["# AXIVEX Phase II - Yosys 7-series technology-mapping results\n",
     f"Tool: `{d['tool']}` · date: {d['date']} · flow: `{d['flow']}` (hierarchy flattened, `check -assert` clean).\n",
     "**These are Yosys results, not Vivado results.** They show how the RTL maps onto Xilinx primitives (LUTx, FDRE, DSP48E1, CARRY4). "
     "Vivado packs LUTs differently, may infer DSP48E1 / registers differently, and is the only source of timing (Fmax, WNS, critical path); "
     "Vivado reports are pending (see `scripts/vivado/synth_impl_p2.tcl`). No timing information appears in this file.\n",
     "Context (AMD DS180, XC7A35T-1CPG236C): 20,800 LUT, 41,600 FF, 90 DSP48E1, 50 RAMB36, 106 user I/O.\n",
     "| design | LUT | FF | DSP48E1 | CARRY4 | BRAM | IBUF+OBUF (ports) | LUT % | FF % | DSP % |", "|---|---|---|---|---|---|---|---|---|---|"]
for r in d["results"]:
    io = r["ibuf"] + r["obuf"]
    L.append(f"| {r['name']} | {r['lut']} | {r['ff']} | {r['dsp']} | {r['carry4']} | {r['bram']} | {io} | {100*r['lut']/CAP['lut']:.1f} | {100*r['ff']/CAP['ff']:.1f} | {100*r['dsp']/CAP['dsp']:.0f} |")
by = {r["name"]: r for r in d["results"]}
def g(n): return by.get(n)
L.append("\n## What the numbers support\n")
p1, e0, abl = g("Phase I axivex_top 4x4 (packed 776-bit interface)"), g("P2 engine 4x4x4 PIPE=0"), g("P2 engine 4x4x4 using Phase I PE (ablation)")
if p1 and e0 and abl:
    L.append(f"* **Removing the duplicate `result` register (ablation, same engine, same flow):** {abl['ff']} FF with the Phase I PE vs {e0['ff']} FF with the Phase II PE "
             f"(difference {abl['ff']-e0['ff']} = 16 PEs x 32 bits); LUT {abl['lut']} -> {e0['lut']}. Both builds use {e0['dsp']} DSP48E1. "
             "Yosys places each accumulator inside a DSP48E1 P-register, which is why the absolute FF count is small; Vivado may differ.")
t_b1 = g("P2 top 4x4x4 banks=1 QUANT=0"); t_b2 = g("P2 top 4x4x4 banks=2 QUANT=1"); t_b2n = g("P2 top 4x4x4 banks=2 QUANT=0")
if p1 and t_b2:
    L.append(f"* **Not an across-the-board saving:** the Phase II top (2 banks, quantiser) uses {t_b2['lut']} LUT vs {p1['lut']} for Phase I (FF: {p1['ff']} -> {t_b2['ff']}). "
             "It contains indexed bank storage, bank-select multiplexers, a result-stream multiplexer and the requantiser, none of which Phase I has. "
             "Only two contributions were isolated by differencing (requantiser, second bank, below); the rest of the increase was not attributed.")
if p1 and t_b2:
    L.append(f"* **Interface width:** Phase I exposes {p1['ibuf']} input and {p1['obuf']} output port bits; the Phase II top exposes {t_b2['ibuf']} and {t_b2['obuf']}. "
             "Phase I cannot be placed in a 106-user-I/O package without a wrapper; the Phase II handshake top is narrow enough for a pin-level design (still unplaced: no board constraints are provided).")
if t_b2n and t_b2:
    L.append(f"* Requantiser cost (banks=2): {t_b2['lut']-t_b2n['lut']} LUT, {t_b2['ff']-t_b2n['ff']} FF.")
if t_b1 and t_b2n:
    L.append(f"* Second bank (double buffering, no quantiser): +{t_b2n['lut']-t_b1['lut']} LUT, +{t_b2n['ff']-t_b1['ff']} FF over a single bank; measured throughput benefit is in `reports/benchmarks/p2_performance.md`.")
sq = [r for r in d["results"] if r["name"].startswith("P2 engine") and "x" in r["name"] and r["params"].get("M") and r["name"].endswith("PIPE=0")]
L.append("* **Scaling (engine only):** DSP48E1 use equals the PE count (one per PE). The XC7A35T has 90 DSP48E1, so the largest square engine that fits DSP-wise is 9x9 (81); "
         "10x10 (100) does not. LUT/FF counts are not monotonic in array size in this table (e.g. 8x8x8 below 6x6x6): Yosys maps accumulators and multiplexers "
         "differently for power-of-two K and for different DSP packings; the cause was not investigated, so no per-PE cost model is claimed.")
L.append("* The engine rows include the packed matrix ports (IBUF/OBUF), which are not usable pins; for a board design use the handshake top.")
open(os.path.join(ROOT, "reports/utilization/p2_yosys_sweep.md"), "w").write("\n".join(L) + "\n")
print("\n".join(L))
