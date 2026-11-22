#!/usr/bin/env bash
# Handshake top-level (axivex2_top): streaming + scenarios across geometries, pipeline,
# bank count and randomised host stalls. Every run is checked three ways:
#   1. self-checking testbench (C vs Python vectors, protocol assertions, error scenarios)
#   2. independent Python verification of the logged ports (verify_top_log.py)
#   3. (optional) LOGS=1 keeps the per-cycle logs under reference/comparison/fixtures/p2 for the Digital Twin tests
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/p2
RTL="rtl/mac_unit.v rtl/array_controller.v rtl/phase2/axivex2_pe.v rtl/phase2/axivex2_array.v rtl/phase2/axivex2_sched.v rtl/phase2/axivex2_engine.v rtl/phase2/axivex2_quant.v rtl/phase2/axivex2_top.v"
# M N K DATA_W ACC_W PIPE BANKS  | plusargs
RUNS=(
 "4 4 4 8 32 0 2 | +NJOBS=24 +SCEN"
 "4 4 4 8 32 0 2 | +NJOBS=24 +WSTALL=30 +RSTALL=40 +CSTALL=20 +SHUF +REWRITE +SEED=7 +QSHIFT=6 +QRELU=1"
 "4 4 4 8 32 1 2 | +NJOBS=24 +SCEN +WSTALL=10 +RSTALL=25 +SEED=3 +QSHIFT=3"
 "4 4 4 8 32 0 1 | +NJOBS=24 +SCEN"
 "4 4 4 8 32 1 1 | +NJOBS=24 +WSTALL=20 +RSTALL=30 +SHUF +SEED=5"
 "3 3 3 8 32 0 2 | +NJOBS=30 +SCEN +SHUF +REWRITE +WSTALL=15 +RSTALL=50 +SEED=11 +QSHIFT=4"
 "2 3 5 8 32 1 2 | +NJOBS=30 +SCEN +SHUF +RSTALL=35 +CSTALL=10 +SEED=13 +QSHIFT=5 +QRELU=1"
 "5 2 3 8 32 0 1 | +NJOBS=30 +SCEN +WSTALL=25 +SEED=17"
 "2 2 2 8 32 0 2 | +NJOBS=30 +SCEN +WSTALL=40 +RSTALL=60 +SHUF +SEED=19 +QSHIFT=2"
 "6 6 6 8 32 1 2 | +NJOBS=12 +SCEN +SHUF +RSTALL=20 +SEED=23 +QSHIFT=8"
)
fail=0; i=-1
for run in "${RUNS[@]}"; do
  i=$((i+1))
  if [ -n "${ONLY:-}" ] && [[ " $ONLY " != *" $i "* ]]; then continue; fi
  cfg=${run%%|*}; opts=${run#*|}
  read -r M N K DW ACC PIPE BANKS <<< "$cfg"
  vec=$(ls reference/test_vectors/p2/M${M}_N${N}_K${K}_D${DW}_A${ACC}_P*.txt | head -1)
  tag="top_M${M}_N${N}_K${K}_P${PIPE}_B${BANKS}_r${i}"
  exe="build/p2/${tag}.out"
  iverilog -g2012 -Wall -Ptb_axivex2_top.M=$M -Ptb_axivex2_top.N=$N -Ptb_axivex2_top.K=$K \
    -Ptb_axivex2_top.DATA_W=$DW -Ptb_axivex2_top.ACC_W=$ACC -Ptb_axivex2_top.PIPE=$PIPE -Ptb_axivex2_top.NUM_BANKS=$BANKS \
    -o "$exe" $RTL tb/phase2/tb_axivex2_top.sv 2>&1 | grep -v "timescale\|sensitive" || true
  log="build/p2/${tag}.log.txt"
  vvp "$exe" +VEC="$vec" +LOG="$log" +OUT="build/p2/${tag}.timing.txt" $opts > "build/p2/${tag}.sim.txt"
  grep -E "tb_axivex2_top M=" "build/p2/${tag}.sim.txt"
  grep -q "TEST_RESULT: PASS" "build/p2/${tag}.sim.txt" || { head -30 "build/p2/${tag}.sim.txt"; fail=1; }
  python3 reference/comparison/verify_top_log.py --cfg $M $N $K $DW $ACC $BANKS --log "$log" | sed 's/^/  /' | head -3 || true
  python3 reference/comparison/verify_top_log.py --cfg $M $N $K $DW $ACC $BANKS --log "$log" > /dev/null || fail=1
  if [ "${LOGS:-0}" = "1" ]; then
    mkdir -p reference/comparison/fixtures/p2
    cp "$log" "reference/comparison/fixtures/p2/${tag}.log.txt"
    echo "$cfg | $opts" > "reference/comparison/fixtures/p2/${tag}.cfg"
  fi
done
[ $fail -eq 0 ] && echo "P2 TOP: ALL RUNS PASSED" || { echo "P2 TOP: FAILURES"; exit 1; }
