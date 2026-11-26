# Phase II demonstration script (target 4:45, hard limit 5:00)

Placeholders: introduce all five members by their real names; do not claim work that was not done. The timings are a plan, rehearse before recording.

| time | content | what must be visible |
|---|---|---|
| 0:00-0:30 | Team (all five names), AXIVEX, what Phase II adds: parameterised engine, handshake interface with double buffering, measured baseline | title slide, bullet list |
| 0:30-1:00 | Recap of Phase I in one sentence; `make test-p1` result line | terminal |
| 1:00-1:50 | Run `make test-p2`: engine configs, top-level streaming, mutation summary (`reports/simulation/mutation_p2.log`: 41/41 killed) | terminal output scrolling, final PASS lines |
| 1:50-2:40 | Digital Twin **P2 Mesh**: pick 3x3, then a 2x3 K=5 config; step clock by clock; show an illegal ACC_W being rejected; Run to DONE -> PASS | mesh, readout, verdict |
| 2:40-3:20 | **P2 Compare**: same matrices, baseline vs PIPE=0 vs PIPE=1; read 64/66 vs 10/13 and 11/14; say "not area-normalised" | comparison table, bars |
| 3:20-4:10 | **P2 Streaming**: banks=2 vs banks=1, show writes accepted while busy, backpressure with high read-stall; 33 vs 47 cycles per job | bank cards, timeline, 1-vs-2 table |
| 4:10-4:40 | Honest status: Yosys numbers exist, **no Vivado timing, no board**; PIPE=1 benefit unmeasured; next steps | `reports/utilization/p2_yosys_sweep.md` |
| 4:40-4:55 | Repo layout and close | file tree |

Commands to have ready: `make test-p2`, `python3 scripts/mutation_test_p2.py`, `cd digital-twin && npm install && npm run dev`.
