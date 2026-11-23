# AXIVEX Phase II - performance (RTL simulation measurements)

All cycle counts below were measured by the Verilog testbenches (Icarus Verilog) and cross-checked against closed-form equations. No clock frequency is used: Fmax requires Vivado timing, which has not been run (see reports/synthesis). Throughput is therefore in MAC/cycle, never MAC/s.

## 1. Single-job engine vs sequential single-MAC baseline

Definitions: *RUN* = cycles in which operands stream (systolic: K+M+N-2+PIPE; baseline: M*N*K). *Total* = start-high cycle 0 to the cycle DONE is visible (systolic adds CLEAR and RETIRE; baseline adds CLEAR). *Utilisation* = MACs / (PEs x RUN cycles). *Speed-up* = baseline cycles / systolic cycles.

| M N K | data/acc | PIPE | PEs | sys RUN | sys total | base RUN | base total | speed-up (RUN) | speed-up (total) | PE util. |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 1 1 | 8/32 | 0 | 1 | 1 | 4 | 1 | 3 | 1.00x | 0.75x | 100.0% |
| 2 2 2 | 8/32 | 0 | 4 | 4 | 7 | 8 | 10 | 2.00x | 1.43x | 50.0% |
| 3 3 3 | 8/32 | 0 | 9 | 7 | 10 | 27 | 29 | 3.86x | 2.90x | 42.9% |
| 4 4 4 | 8/32 | 0 | 16 | 10 | 13 | 64 | 66 | 6.40x | 5.08x | 40.0% |
| 4 4 4 | 8/32 | 1 | 16 | 11 | 14 | 64 | 66 | 5.82x | 4.71x | 36.4% |
| 2 3 5 | 8/32 | 0 | 6 | 8 | 11 | 30 | 32 | 3.75x | 2.91x | 62.5% |
| 5 2 3 | 8/32 | 1 | 10 | 9 | 12 | 30 | 32 | 3.33x | 2.67x | 33.3% |
| 3 4 7 | 12/32 | 0 | 12 | 12 | 15 | 84* | 86* | 7.00x | 5.73x | 58.3% |
| 4 4 4 | 8/18 | 0 | 16 | 10 | 13 | 64 | 66 | 6.40x | 5.08x | 40.0% |
| 4 4 8 | 8/19 | 1 | 16 | 15 | 18 | 128* | 130* | 8.53x | 7.22x | 53.3% |
| 3 3 3 | 4/10 | 1 | 9 | 8 | 11 | 27* | 29* | 3.38x | 2.64x | 37.5% |
| 4 4 4 | 16/40 | 0 | 16 | 10 | 13 | 64* | 66* | 6.40x | 5.08x | 40.0% |
| 6 6 6 | 8/32 | 0 | 36 | 16 | 19 | 216* | 218* | 13.50x | 11.47x | 37.5% |
| 8 8 8 | 8/32 | 1 | 64 | 23 | 26 | 512 | 514 | 22.26x | 19.77x | 34.8% |

Baseline cycles are RTL-measured (tb_baseline_single_mac) except the entries marked `*`, which come from the closed-form M*N*K (+2) because no baseline simulation was run for that configuration. The baseline uses ONE MAC and ~M*N*ACC_W result flip-flops; the systolic engine uses M*N MACs. Speed-up is therefore not area-normalised; see the resource tables.

## 2. Streaming through the handshake top (32 back-to-back jobs, host never stalls, results always drained)

*Steady period* = mean cycles between consecutive DONE pulses after the pipeline fills (jobs 5..32). *Load* = first write to commit for one job (the host port moves one element per cycle). *Compute* = launch to DONE for one job. *Drain* = first to last result transfer for one job. MAC/cycle = jobs x M*N*K / (first write of job 1 to last result of job 32).

| M N K | PIPE | banks | load | compute | drain | steady period | min..max | MAC/cycle (whole run) | one-job latency (write to last result) |
|---|---|---|---|---|---|---|---|---|---|
| 2 2 2 | 0 | 1 | 8 | 8 | 4 | 17.0 | 17..17 | 0.469 | 19 |
| 2 2 2 | 0 | 2 | 8 | 8 | 4 | 12.0 | 12..12 | 0.655 | 19 |
| 4 4 4 | 0 | 1 | 32 | 14 | 16 | 47.0 | 47..47 | 1.349 | 61 |
| 4 4 4 | 0 | 2 | 32 | 14 | 16 | 33.0 | 33..33 | 1.889 | 61 |
| 4 4 4 | 1 | 2 | 32 | 15 | 16 | 33.0 | 33..33 | 1.888 | 62 |
| 8 8 8 | 0 | 1 | 128 | 26 | 64 | 155.0 | 155..155 | 3.262 | 217 |
| 8 8 8 | 0 | 2 | 128 | 26 | 64 | 129.0 | 129..129 | 3.886 | 217 |
| 6 6 6 | 0 | 2 | 72 | 20 | 36 | 73.0 | 73..73 | 2.892 | 127 |

### Reading the streaming table

* With one element per cycle on the host write port, loading A and B costs M*K+K*N cycles per job. For small arrays this is longer than the compute window, so the accelerator is **interface-bound**, not compute-bound. Double buffering (banks = 2) hides compute and drain behind the load of the next job; banks = 1 serialises load, compute and drain.
* Analytical interface bound (cross-check, not a measurement): with double buffering the steady period equals the load time M*K+K*N plus the commit cycle, so throughput is bounded by M*N*K / (M*K+K*N+1) MAC/cycle: 1.94 for 4x4x4, 3.97 for 8x8x8. The measured whole-run values sit just below those bounds (they include pipeline fill and the final drain). The compute window itself is not the limit.
* MACs per loaded element grow as M*N/(M+N), so a larger array only helps if the host port can feed it; the one-element-per-cycle write port caps throughput regardless of PE count. Widening the write port is the obvious next step and is not implemented.
