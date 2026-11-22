#!/usr/bin/env bash
# Single-MAC baseline testbench over a representative subset of the engine configurations.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/p2
fail=0
DEFAULT_CFGS=("2 2 2 8 32 0" "3 3 3 8 32 0" "4 4 4 8 32 0" "2 3 5 8 32 0" "5 2 3 8 32 0" "4 4 4 8 18 0" "1 1 1 8 32 0" "8 8 8 8 32 0")
if [ -n "${BASE_CFG:-}" ]; then CFGLIST=("$BASE_CFG"); else CFGLIST=("${DEFAULT_CFGS[@]}"); fi
for cfg in "${CFGLIST[@]}"; do
  read -r M N K DW ACC PIPE <<< "$cfg"
  tag="M${M}_N${N}_K${K}_D${DW}_A${ACC}_P${PIPE}"
  vec="reference/test_vectors/p2/${tag}.txt"
  [ -f "$vec" ] || { python3 - "$M" "$N" "$K" "$DW" "$ACC" "$PIPE" <<'PY'
import sys; sys.path.insert(0, "reference")
import p2_model as pm
cfg = tuple(int(x) for x in sys.argv[1:7])
import os
os.makedirs(os.path.dirname(pm.vec_path(cfg)), exist_ok=True)
pm.write_vectors(pm.vec_path(cfg), pm.directed(*cfg[:3], cfg[3]) + pm.random_cases(*cfg[:3], cfg[3], 20261121, 64))
PY
  }
  exe="build/p2/base_${tag}.out"
  iverilog -g2012 -Wall -Ptb_baseline_single_mac.M=$M -Ptb_baseline_single_mac.N=$N -Ptb_baseline_single_mac.K=$K \
    -Ptb_baseline_single_mac.DATA_W=$DW -Ptb_baseline_single_mac.ACC_W=$ACC \
    -o "$exe" rtl/mac_unit.v rtl/phase2/baseline_single_mac.v tb/phase2/tb_baseline_single_mac.sv
  vvp "$exe" +VEC="$vec" +OUT="build/p2/base_${tag}.rtl.txt" > "build/p2/base_${tag}.log"
  grep -E "tb_baseline_single_mac M=" "build/p2/base_${tag}.log"
  grep -q "TEST_RESULT: PASS" "build/p2/base_${tag}.log" || { head -20 "build/p2/base_${tag}.log"; fail=1; }
  if [ "${FIXTURES:-0}" = "1" ]; then mkdir -p reference/comparison/fixtures/p2; cp "build/p2/base_${tag}.rtl.txt" "reference/comparison/fixtures/p2/baseline_${tag}.txt"; fi
  python3 reference/comparison/compare_p2.py baseline --cfg $M $N $K $DW $ACC $PIPE --vec "$vec" --rtl "build/p2/base_${tag}.rtl.txt" || fail=1
done
[ $fail -eq 0 ] && echo "P2 BASELINE: ALL PASSED" || { echo "P2 BASELINE: FAILURES"; exit 1; }
