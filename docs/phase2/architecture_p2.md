# AXIVEX Phase II — architecture and interface contract

Phase I (`rtl/*.v`, `axivex_top`) is unchanged. Phase II adds `rtl/phase2/` and reuses two Phase I modules verbatim:
`mac_unit.v` and `array_controller.v`.

## Module map

| module | role | relation to Phase I |
|---|---|---|
| `axivex2_pe.v` | PE: registered A/B forwarding with valid/last, one accumulator, `result_valid` | Phase I PE without the duplicate `result` register (`result` is the accumulator) |
| `axivex2_array.v` | `M x N` mesh (generate loops), flat index `i*N+j` | generalises `systolic_array_4x4.v` |
| `axivex2_sched.v` | skew scheduler for `M x K` by `K x N`, optional registered outputs (`PIPE`) | generalises `skew_scheduler.v` |
| `axivex2_engine.v` | one job: controller + scheduler + mesh + per-PE result tracker; packed matrices | replaces input latch + output buffer; results stay in the PEs |
| `axivex2_quant.v` | optional requantiser: round-half-up, arithmetic shift, ReLU, saturate | new |
| `axivex2_top.v` | handshake interface, 1 or 2 input banks, result stream, error flags | replaces `matrix_data_interface.v` + `axivex_top.v` for Phase II use |
| `baseline_single_mac.v` | sequential engine with ONE MAC, same launch/done contract | new (measured baseline) |

## Parameters

`M, N, K, DATA_W, ACC_W, PIPE` (engine); `NUM_BANKS, QUANT_EN, OUT_W, SH_W` (top). `AW`, `RW` in the top are derived widths.
Elaboration-time checks (`generate` + `$error`; enforced by Verilator and Yosys, **not** by Icarus Verilog):
`M,N,K >= 1`, `DATA_W >= 2`, `ACC_W >= 2*DATA_W + ceil(log2 K)`, `PIPE in {0,1}`, `NUM_BANKS in {1,2}`, `2 <= OUT_W <= min(31, IN_W)`.
The accumulator bound is tight for power-of-two K: 4 products of (-128)(-128) = 65536 need 18 signed bits (17 overflow).

## Timing equations (start-high cycle = 0; verified by testbench, Python model and Digital Twin)

| quantity | value |
|---|---|
| A[i][k] presented / B[k][j] presented | `t = i+k` / `t = j+k` (+PIPE) |
| MAC at PE(i,j) for term k | `t = i+j+k + PIPE` |
| RUN window | `K+M+N-2+PIPE` cycles |
| `result_valid` of PE(i,j) | cycle after its last MAC |
| RETIRE | 1 cycle |
| DONE visible at | `K+M+N+1+PIPE` (13 for 4x4x4 PIPE=0; 14 with PIPE=1) |
| baseline DONE visible at | `M*N*K + 2` (66 for 4x4x4) |

## Engine interface (`axivex2_engine`)

Packed row-major: `A[i][k] = a_mat[(i*K+k)*DATA_W +: DATA_W]`, `B[k][j] = b_mat[(k*N+j)*DATA_W +: DATA_W]`, `C[i][j] = c_flat[(i*N+j)*ACC_W +: ACC_W]`.
`launch` is a 1-cycle strobe honoured only while `ready` (= `!busy`); it is also accepted in the DONE cycle (back-to-back).
`a_mat/b_mat` are **not** latched: the caller holds them stable from launch to done. `c_flat` is the PE accumulator array; it is valid
from DONE until the next accepted launch (`c_valid`). `result_error` latches if any PE reports a second result.

## Handshake interface (`axivex2_top`)

| channel | signals | rule |
|---|---|---|
| write | `wr_valid, wr_ready, wr_sel, wr_addr, wr_data` | one element per transfer; `wr_ready = (a bank is free) & !commit_valid`; address `i*K+k` (A) or `k*N+j` (B); out-of-range address is consumed, dropped, flagged |
| commit | `commit_valid, commit_ready` | `commit_ready = a bank is free`; an incomplete bank (any element never written) is consumed but **rejected** and flagged; its data are kept |
| result | `res_valid, res_ready, res_data, res_index, res_last` | row-major C, one element per transfer, exact `ACC_W` value |
| quantised view | `q_shift, q_relu, res_q` | `res_q = sat(relu?((res_data + 2^(shift-1)) >>> shift))`; `shift >= IN_W` gives 0 |
| status | `busy, done, jobs_queued, err_flags, err_clr` | `err_flags = {result_error, incomplete_commit, bad_address}`, sticky until `err_clr` |

### Bank queue

```
host fills tail bank --commit--> [committed] --launch--> [engine running] --done--> bank released
```
* `NUM_BANKS=2`: two-entry queue; the host can fill one bank while the engine computes from the other. A bank is released by the job's `done` pulse.
* `NUM_BANKS=1`: host and engine share the bank; loading cannot overlap compute (measured counter-example).
* Launch requires: a committed job, no job in flight, engine ready, and the previous result stream fully drained (`out_pending = 0`).
  Results live in the PE accumulators, so they must be drained before the next CLEAR.
* Backpressure exists only at job boundaries (no free bank, results not drained). There is **no** stall inside a running job.
* `wr_ready` depends combinationally on `commit_valid` (a write in the commit cycle would land in the bank being committed).

### Measured timeline, 4x4x4, 2 banks, host never stalls (cycle numbers from `reports/benchmarks`, tb run)

```
job 0: first write 5 .. commit 36 | launch 37 .. done 50 | result stream 51 .. 66
job 1: first write 38 (overlaps job 0's compute) .. commit 69 | launch 70 .. done 83 | results 84 .. 99
steady state: one DONE every 33 cycles (= 32 writes + 1 commit); compute (14) and drain (16) are hidden behind the next load
single bank (measured): 47 cycles per job = 32 load + the 15 cycles from commit to bank release (launch, 13-cycle job, release); the result drain (16) overlaps the next load
```
The write port moves one element per cycle, so load (`M*K+K*N` cycles) bounds throughput: `MAC/cycle <= M*N*K / (M*K+K*N+1)`.

## What did NOT change / not implemented

No internal stall propagation, no tiling of matrices larger than the array, no other dataflow (see `dataflow_evaluation.md`),
no board pin constraints. PIPE=1 is functionally verified; its effect on Fmax is unmeasured (needs Vivado).
