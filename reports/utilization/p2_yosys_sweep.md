# AXIVEX Phase II - Yosys 7-series technology-mapping results

Tool: `Yosys 0.33 (git sha1 2584903a060)` · date: 2026-11-23 · flow: `synth_xilinx -family xc7 -flatten` (hierarchy flattened, `check -assert` clean).

**These are Yosys results** They show how the RTL maps onto Xilinx primitives (LUTx, FDRE, DSP48E1, CARRY4). Vivado packs LUTs differently, may infer DSP48E1 / registers differently, and is the only source of timing (Fmax, WNS, critical path); Vivado reports are pending (see `scripts/vivado/synth_impl_p2.tcl`). No timing information appears in this file.

Context (AMD DS180, XC7A35T-1CPG236C): 20,800 LUT, 41,600 FF, 90 DSP48E1, 50 RAMB36, 106 user I/O.

| design | LUT | FF | DSP48E1 | CARRY4 | BRAM | IBUF+OBUF (ports) | LUT % | FF % | DSP % |
|---|---|---|---|---|---|---|---|---|---|
| Phase I axivex_top 4x4 (packed 776-bit interface) | 202 | 1399 | 16 | 6 | 0 | 776 | 1.0 | 3.4 | 18 |
| P2 engine 4x4x4 PIPE=0 | 221 | 124 | 16 | 18 | 0 | 776 | 1.1 | 0.3 | 18 |
| P2 engine 4x4x4 PIPE=1 | 231 | 196 | 16 | 18 | 0 | 776 | 1.1 | 0.5 | 18 |
| P2 engine 4x4x4 using Phase I PE (ablation) | 237 | 636 | 16 | 18 | 0 | 776 | 1.1 | 1.5 | 18 |
| Single-MAC baseline 4x4x4 | 1839 | 523 | 1 | 9 | 0 | 775 | 8.8 | 1.3 | 1 |
| P2 top 4x4x4 banks=2 QUANT=1 | 1973 | 680 | 16 | 42 | 0 | 80 | 9.5 | 1.6 | 18 |
| P2 top 4x4x4 banks=2 QUANT=0 | 1780 | 680 | 16 | 25 | 0 | 80 | 8.6 | 1.6 | 18 |
| P2 top 4x4x4 banks=1 QUANT=1 | 1142 | 422 | 16 | 42 | 0 | 80 | 5.5 | 1.0 | 18 |
| P2 top 4x4x4 banks=1 QUANT=0 | 914 | 422 | 16 | 25 | 0 | 80 | 4.4 | 1.0 | 18 |
| P2 top 4x4x4 banks=2 PIPE=1 | 1965 | 752 | 16 | 42 | 0 | 80 | 9.4 | 1.8 | 18 |
| P2 engine 2x2x2 PIPE=0 | 68 | 20 | 4 | 6 | 0 | 200 | 0.3 | 0.0 | 4 |
| P2 engine 3x3x3 PIPE=0 | 199 | 37 | 9 | 19 | 0 | 440 | 1.0 | 0.1 | 10 |
| P2 engine 5x5x5 PIPE=0 | 729 | 251 | 25 | 45 | 0 | 1208 | 3.5 | 0.6 | 28 |
| P2 engine 6x6x6 PIPE=0 | 861 | 416 | 36 | 54 | 0 | 1736 | 4.1 | 1.0 | 40 |
| P2 engine 8x8x8 PIPE=0 | 688 | 863 | 64 | 43 | 0 | 3080 | 3.3 | 2.1 | 71 |
| P2 engine 9x9x9 PIPE=0 | 3964 | 1145 | 81 | 94 | 0 | 3896 | 19.1 | 2.8 | 90 |
| P2 engine 10x10x10 PIPE=0 | 3366 | 1466 | 100 | 99 | 0 | 4808 | 16.2 | 3.5 | 111 |
| P2 top 2x2x2 banks=2 | 881 | 166 | 4 | 39 | 0 | 76 | 4.2 | 0.4 | 4 |
| P2 top 6x6x6 banks=2 | 4426 | 1655 | 36 | 83 | 0 | 84 | 21.3 | 4.0 | 40 |
| P2 top 8x8x8 banks=2 | 5284 | 3053 | 64 | 66 | 0 | 84 | 25.4 | 7.3 | 71 |
| P2 engine 4x4x4 DATA_W=4 ACC_W=12 | 1212 | 348 | 0 | 66 | 0 | 328 | 5.8 | 0.8 | 0 |
| P2 engine 4x4x4 DATA_W=16 ACC_W=40 | 349 | 188 | 16 | 18 | 0 | 1160 | 1.7 | 0.5 | 18 |
| P2 engine 4x4x8 (K=8) ACC_W=32 | 292 | 125 | 16 | 20 | 0 | 1032 | 1.4 | 0.3 | 18 |

## What the numbers support

* **Removing the duplicate `result` register (ablation, same engine, same flow):** 636 FF with the Phase I PE vs 124 FF with the Phase II PE (difference 512 = 16 PEs x 32 bits); LUT 237 -> 221. Both builds use 16 DSP48E1. Yosys places each accumulator inside a DSP48E1 P-register, which is why the absolute FF count is small; Vivado may differ.
* **Not an across-the-board saving:** the Phase II top (2 banks, quantiser) uses 1973 LUT vs 202 for Phase I (FF: 1399 -> 680). It contains indexed bank storage, bank-select multiplexers, a result-stream multiplexer and the requantiser, none of which Phase I has. Only two contributions were isolated by differencing (requantiser, second bank, below); the rest of the increase was not attributed.
* **Interface width:** Phase I exposes 259 input and 517 output port bits; the Phase II top exposes 25 and 55. Phase I cannot be placed in a 106-user-I/O package without a wrapper; the Phase II handshake top is narrow enough for a pin-level design (still unplaced: no board constraints are provided).
* Requantiser cost (banks=2): 193 LUT, 0 FF.
* Second bank (double buffering, no quantiser): +866 LUT, +258 FF over a single bank; measured throughput benefit is in `reports/benchmarks/p2_performance.md`.
* **Scaling (engine only):** DSP48E1 use equals the PE count (one per PE). The XC7A35T has 90 DSP48E1, so the largest square engine that fits DSP-wise is 9x9 (81); 10x10 (100) does not. LUT/FF counts are not monotonic in array size in this table (e.g. 8x8x8 below 6x6x6): Yosys maps accumulators and multiplexers differently for power-of-two K and for different DSP packings; the cause was not investigated, so no per-PE cost model is claimed.
* The engine rows include the packed matrix ports (IBUF/OBUF), which are not usable pins; for a board design use the handshake top.
