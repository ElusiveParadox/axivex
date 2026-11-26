# Phase II verification

Everything here is run by `make test-p2` (plus `make mutation-p2`, `make test-twin`). Phase I tests are untouched and still run via `make test-p1`.

## Layers

| layer | what | files | result (Icarus Verilog 12.0, Verilator 5.020) |
|---|---|---|---|
| Python model | independent triple-loop matmul, vector generator, closed-form cycle counts, requant reference | `reference/p2_model.py`, `reference/test_p2_model.py` | 6 unit tests |
| PE | Phase I PE testbench re-targeted unchanged to `axivex2_pe` + extra checks (misaligned valid/last, forwarding, result == acc) | `scripts/run_p2_pe.sh`, `tb/phase2/tb_axivex2_pe_extra.sv` | 42 + 26 checks, 0 errors |
| engine | 14 configs x 78 vectors; per-cycle monitor; scenarios; fault injection | `tb/phase2/tb_axivex2_engine.sv`, `scripts/run_p2_engine.sh`, `reference/comparison/compare_p2.py` | 0 failures (also with random idle gaps) |
| baseline | single-MAC engine, 8 configs x 78 vectors, busy-launch | `tb/phase2/tb_baseline_single_mac.sv` | 624 jobs, 0 failures |
| quantiser | exhaustive 12-bit input x 16 shifts x relu; 32-to-8 bit edges + random | `tb/phase2/tb_axivex2_quant.sv`, `scripts/run_p2_quant.sh` | 131,072 + 120,384 checks, 0 errors |
| handshake top | 10 runs, 252 streamed jobs: random stalls, shuffled/rewritten writes, error and reset scenarios | `tb/phase2/tb_axivex2_top.sv`, `scripts/run_p2_top.sh`, `reference/comparison/verify_top_log.py` | 0 errors; Python log check PASS |
| lint | Verilator `-Wall` on 22 parameter sets; 10 illegal parameter sets must be REJECTED | `scripts/run_p2_lint.sh` | all ok / all rejected |
| mutation | 42 injected single-line bugs | `scripts/mutation_test_p2.py`, `reports/simulation/mutation_p2.log` | 41/41 non-equivalent killed, 1 equivalent (justified in the script) |
| Digital Twin | engine, baseline, top models vs RTL fixtures; UI wiring | `digital-twin/src/tests/engine2.test.ts`, `ui2.test.tsx` | 93 tests pass (25 are Phase I) |

## Engine monitor (every cycle, every PE)

A/B valid equal; last markers equal on a fire; accumulator == previous + (fire ? a*b : 0) (also checked across CLEAR and reset); MAC only in RUN, exactly at
`t = i+j+k+PIPE`, with `A[i][k]`, `B[k][j]`, in order, `last` only on `k = K-1`; exactly one `result_valid` per PE at cycle `K+i+j+PIPE`;
RUN = `K+M+N-2+PIPE`, RETIRE = 1, total = `K+M+N+1+PIPE`, MACs = `M*N*K`; busy/done/ready consistent with the FSM; `c_valid` low while busy;
C equals the Python reference for every vector.

Scenarios: reset in IDLE, CLEAR, RUN, RETIRE, DONE (next job must be exact: no stale sums or valid bits); launch while busy ignored;
back-to-back launch inside the DONE cycle; random gaps. Fault injection by `force`: a duplicate result must latch `result_error` (cleared by the next launch);
a suppressed result must keep the controller in RETIRE with `done = 0` (the "no premature completion" requirement).

## Top-level checks

Per cycle: `jobs_queued <= NUM_BANKS`; no ready with no free bank; `wr_ready` low while `commit_valid`; no result stream while busy; `res_index`/`res_last` consistent.
Per run: done pulse count equals job count, no error flag in clean runs, double buffering overlapped load and compute (2 banks) / never did (1 bank).
Scenarios E1..E6: bad address (when encodable), incomplete commit rejected and later completed, **stale mask after a successful commit**, backpressure with
three jobs and no draining, write+commit in the same cycle, reset mid-load / while busy / with results pending.
E1 is skipped for geometries whose address space has no out-of-range code (e.g. 4x4x4: 16 elements, 4 address bits).

The Python verifier rebuilds expected results from the logged ports only (accepted writes, accepted commits, bank completeness) and checks the result stream,
`jobs_queued = accepted commits - done pulses`, and `res_q` against the Python requantiser, so it does not trust the testbench's own bookkeeping.

## Cross-validation with the Digital Twin

`make fixtures-p2` writes per-cycle RTL traces (engine, first 4 jobs of each config), result files, baseline results and 10 top-level port logs
(16,271 cycles, including reset and error scenarios). The TypeScript models must reproduce every traced cycle, every result and cycle count, and every output of every
logged cycle of the handshake top. Not a formal equivalence proof.

## Bugs and gaps that testing actually revealed (Phase II development)

RTL:
1. **Quantiser rounding constant wrapped to 0** when `shift >= IN_W+1` (found by the exhaustive 12-bit test; the default 32-bit configuration could never reach it). Fixed: `shift >= IN_W` returns 0 explicitly.
2. **Quantiser shift became logical** after a first fix because mixing an unsigned concatenation into a `?:` made the whole expression unsigned (same test caught it). Fixed with a separate signed wire.
3. Verilator width warnings in non-default configurations (e.g. 3x3, K=5; single bank) found by the parameter sweep; fixed.

Tooling / portability:
4. Yosys 0.33 cannot evaluate a user constant function used in port widths; replaced by `$clog2` header parameters.
5. Icarus does not enforce generate-time `$error`; negative tests use Verilator.
6. Yosys re-elaborates after each `chparam`; multiple parameters must be set in one command.

Testbench / checker (not RTL bugs): wrong expected-latency constant (K+M+N+2 instead of +1), a `c_valid` check that wrongly fired in IDLE after DONE,
trace rows attributed to the next job under back-to-back launch, a mid-cycle stimulus race that dropped one result element, a busy-launch loop without a timeout.

Verification gaps found by the mutation test (first run: 6 survivors): no PE-level test for misaligned valid/last; duplicate-result and early-retire defences never exercised;
no commit-after-commit with an incomplete second bank (stale completeness mask). Each was closed with a new test and the mutants now die. One survivor is equivalent (redundant pointer reset).

No bug was found in the engine datapath, scheduler or bank queue by the tests; that is a statement about the tested configurations, not a proof.

## Not covered

Formal verification, gate-level simulation, Vivado-simulated timing, `NUM_BANKS` other than 1/2, `PIPE` other than 0/1, configurations beyond those listed in `ENGINE_CONFIGS` and the top RUNS table,
simultaneous `err_clr` with an error event (clear wins; untested).
