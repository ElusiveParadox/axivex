# AXIVEX technical interview preparation (Phase I + Phase II)

Answers are grounded in what exists in this repository. Where something was not measured, the answer says so — say the same in the interview.
File names are given so you can open the code while answering.

## Computer architecture

**What is a systolic array?** A regular grid of processing elements where data moves rhythmically between neighbours through registers, so each operand fetched once is reused
by many PEs. Here: 16 (Phase I) or `M x N` (Phase II) PEs, A moves east, B moves south, one registered hop per clock.

**Why multiple PEs?** To perform `M*N` MACs per cycle instead of one. Measured: 4x4x4 compute window 10 cycles vs 64 for a single MAC (6.40x compute-only, 5.08x including CLEAR/RETIRE/DONE) — `reports/benchmarks/p2_performance.md`.
Caveat to volunteer: not area-normalised (16 DSP48E1 vs 1).

**Output-stationary vs weight-stationary?** Output-stationary keeps `C[i][j]` in the PE that computes it; no partial sums travel, results are read from the accumulators.
Weight-stationary keeps weights in the PEs and moves partial sums; it pays off with weight reuse across many activations. AXIVEX jobs have no such reuse and the measured limit is the host port,
so a second dataflow was evaluated and deliberately not built (`docs/phase2/dataflow_evaluation.md`).

**Parallelism vs pipelining?** Parallelism: many PEs doing MACs in the same cycle. Pipelining: splitting one path into stages. AXIVEX uses both: PEs in parallel, registered hops between them,
and (optionally, `PIPE=1`) a registered scheduler output.

**Throughput vs latency?** Latency: 13 cycles for one 4x4x4 job. Throughput: with the handshake top and double buffering one job completes every 33 cycles (1.889 MAC/cycle measured over 32 jobs),
because loading 32 elements at 1 element/cycle dominates. Latency of a single tile is not the throughput of a stream.

## RTL design

**Blocking vs nonblocking?** Registers use nonblocking (`<=`) so all flops sample pre-edge values; combinational logic uses continuous assigns / blocking. The PE's final result relies on this:
`acc <= acc + product` uses the old `acc` plus the current product, so the final MAC is included.

**Signed arithmetic / width extension?** Operands are declared `signed`; the 16-bit product is sign-extended (not zero-extended) to ACC_W (`mac_unit.v`). A Verilog trap that bit this project:
in `axivex2_quant.v`, putting an unsigned concatenation in a `?:` made the whole expression unsigned, so `>>>` became a logical shift — caught by the exhaustive test and fixed with a separate signed wire.

**Registers vs combinational?** Every PE-to-PE hop is a register. The Phase I scheduler is combinational (counter -> compare -> mux -> operand); `PIPE=1` registers it.

**Reset strategy?** Synchronous active-low `rst_n` everywhere; `clear_acc` additionally zeroes a PE (one CLEAR cycle per job). Reset in every FSM state is tested and the next job must be exact.

**FSM design?** IDLE -> CLEAR -> RUN -> RETIRE -> DONE (`array_controller.v`, reused unchanged in Phase II). RETIRE waits for the result tracker, not a fixed count.

## AXIVEX-specific

**Why INT8 and INT32?** INT8 operands are cheap (one DSP48E1 per MAC) and typical for inference; the 16-bit product summed over K needs `2*DATA_W + ceil(log2 K)` bits, so 32 bits is generous for small K.
Phase II makes the widths parameters and enforces the bound at elaboration; the bound is tight for power-of-two K (4 x 128 x 128 = 65536 needs 18 signed bits).

**Why output-stationary?** Simplest ownership (one PE = one output), no partial-sum routing, easy to explain and verify.

**How is data skewed?** Row `i` presents `A[i][k]` at `t = i+k`; column `j` presents `B[k][j]` at `t = j+k`; both arrive at PE(i,j) at `t = i+j+k`. `last` flags travel with each operand
(a global last pulse would be wrong because every PE finishes at a different cycle).

**How are results collected?** Phase I: an output buffer captures each PE's `result_valid` pulse. Phase II: no copy — results stay in the PE accumulators; a per-PE valid bit tracks completion; the result stream reads them out
row-major after DONE.

**How does the controller know it is finished?** It counts actual result pulses (`all_captured_next`), not elapsed cycles. Fault injection proves it: with a result suppressed the controller stays in RETIRE and never raises DONE.

**What if valid signals are misaligned?** The PE only fires when both are valid and the testbench flags any `a_valid != b_valid`. Mutants that fire on A-or-B valid are killed by the PE test.

**Maximum MACs per cycle?** `M*N` (16 for 4x4). Actually achieved: at most 12 in any cycle of a 4x4x4 job (1,3,6,10,12,12,10,6,3,1).

**How is PE utilisation measured?** MACs / (PEs x RUN cycles) from the cycle trace: 64 / (16 x 10) = 40% for 4x4x4. Larger arrays: 34.8% for 8x8x8 with PIPE=1. Fill and drain grow with `M+N`.

## Verification

**How does the golden model work?** `reference/matrix_model.py` and `reference/p2_model.py`: textbook triple loop on Python integers; it shares no scheduling code with the RTL.

**How are random tests generated?** Seeded `random.Random` (Phase I seed 20261116; Phase II 20261121), vectors written to files, RTL reads them, compares C and cycle counts, Python re-checks the RTL output.

**What errors did testing reveal?** (only real ones, see `verification_p2.md`) quantiser rounding-constant wrap for `shift >= IN_W+1`; quantiser logical-vs-arithmetic shift; Yosys/Icarus/Verilator tool differences;
testbench bugs (off-by-one expected latency, a stimulus race). The mutation test exposed six verification gaps, now closed. No engine datapath bug was found by the tests.

**How are waveforms interpreted?** `make wave` / `make wave-p2`, open with GTKWave. Look for the anti-diagonal of `result_valid` pulses (cycles 3..9 for 4x4x4) and for writes accepted while `busy` (double buffering).

**How is RTL/browser-model equivalence established?** The TypeScript models replay RTL-generated per-cycle traces (every PE, every cycle), result files, and 16,271 cycles of handshake-top port logs and must match exactly (`engine2.test.ts`).
It is cross-validation, not a formal proof.

## Performance

**How much faster is systolic in the experiment?** 4x4x4: 10 vs 64 compute cycles (6.40x), 13 vs 66 total (5.08x). 8x8x8 with PIPE=1: 23 vs 512 (22.3x). For 1x1x1 the systolic engine is slower end to end (4 vs 3 cycles).

**What is the critical path?** Unknown: no Vivado timing was run. Hypothesis (unmeasured): in Phase I, counter -> subtract/compare -> operand mux -> multiplier on edge PEs; `PIPE=1` removes the mux from that path at the cost of one cycle. Say it is a hypothesis.

**Which FPGA resources?** Yosys (not Vivado) 7-series mapping: 4x4x4 engine 221 LUT / 124 FF / 16 DSP48E1; handshake top (2 banks + quantiser) 1973 LUT / 680 FF / 16 DSP48E1 / 80 port bits (`reports/utilization/p2_yosys_sweep.md`).

**What limits scaling?** (1) DSP48E1 count: one per PE, 90 on an XC7A35T, so 9x9 is the DSP ceiling; (2) the host write port: throughput <= `M*N*K/(M*K+K*N+1)` MAC/cycle; (3) utilisation of an isolated tile falls with array size.

**Trade-offs made?** Dropped the duplicate result register and the output buffer (512 FF in the engine, ablation-measured) but results must be drained before the next launch; double buffering costs +866 LUT / +258 FF and gives 47 -> 33 cycles per job;
requantiser costs 193 LUT; `PIPE=1` costs a cycle for an unmeasured timing benefit.

## Questions to expect and honest answers

* *"Did you run it on an FPGA?"* No board was used; no Vivado reports exist. Everything is simulation and Yosys mapping. Vivado scripts exist and were only dry-run with a Tcl stub.
* *"Is the baseline fair?"* Cycle counts: yes, both are RTL measured on the same vectors. Area: no (16 MACs vs 1); resource tables are given next to the speed-up.
* *"What would you do next?"* Run Vivado (Fmax, critical path, is PIPE=1 worth a cycle); widen the host port; tiling for matrices larger than the array.
