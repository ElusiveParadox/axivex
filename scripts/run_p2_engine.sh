#!/usr/bin/env bash
# Run the Phase II engine testbench for every configuration in reference/p2_model.py
# (or one config: scripts/run_p2_engine.sh M N K DATA_W ACC_W PIPE).
# Extra env: OPTS="+SCEN +GAPS", TRACE=1 (write per-cycle traces to reference/comparison/fixtures/p2)
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/p2
OPTS=${OPTS:-"+SCEN"}
if [ "$#" -eq 6 ]; then CFGS="$*"; else
  CFGS=$(python3 - <<'PY'
import sys; sys.path.insert(0, "reference")
import p2_model as m
print("\n".join(" ".join(map(str, c)) for c in m.ENGINE_CONFIGS))
PY
)
fi
RTL="rtl/mac_unit.v rtl/array_controller.v rtl/phase2/axivex2_pe.v rtl/phase2/axivex2_array.v rtl/phase2/axivex2_sched.v rtl/phase2/axivex2_engine.v"
fail=0
while read -r M N K DW ACC PIPE; do
  [ -z "${M:-}" ] && continue
  tag="M${M}_N${N}_K${K}_D${DW}_A${ACC}_P${PIPE}"
  vec=$(ls reference/test_vectors/p2/M${M}_N${N}_K${K}_D${DW}_A${ACC}_P*.txt 2>/dev/null | head -1 || true)
  [ -n "$vec" ] || { echo "no vector file for geometry ${tag} (run: python3 reference/p2_model.py)"; exit 1; }
  exe="build/p2/eng_${tag}.out"
  iverilog -g2012 -Wall -Ptb_axivex2_engine.M=$M -Ptb_axivex2_engine.N=$N -Ptb_axivex2_engine.K=$K \
    -Ptb_axivex2_engine.DATA_W=$DW -Ptb_axivex2_engine.ACC_W=$ACC -Ptb_axivex2_engine.PIPE=$PIPE \
    -o "$exe" $RTL tb/phase2/tb_axivex2_engine.sv
  extra=""
  if [ "${TRACE:-0}" = "1" ]; then
    mkdir -p reference/comparison/fixtures/p2
    extra="+TRACE=reference/comparison/fixtures/p2/trace_${tag}.txt +TRACE_N=${TRACE_N:-6}"
    FIXRES="reference/comparison/fixtures/p2/res_${tag}.txt"
  fi
  vvp "$exe" +VEC="$vec" +OUT="build/p2/eng_${tag}.rtl.txt" $OPTS $extra > "build/p2/eng_${tag}.log" || { echo "vvp failed for ${tag}"; fail=1; }
  grep -E "tb_axivex2_engine M=" "build/p2/eng_${tag}.log"
  if [ "${TRACE:-0}" = "1" ]; then cp "build/p2/eng_${tag}.rtl.txt" "$FIXRES"; fi
  grep -q "TEST_RESULT: PASS" "build/p2/eng_${tag}.log" || { cat "build/p2/eng_${tag}.log" | head -30; fail=1; }
  python3 reference/comparison/compare_p2.py engine --cfg $M $N $K $DW $ACC $PIPE --vec "$vec" --rtl "build/p2/eng_${tag}.rtl.txt" \
    $( [ "${TRACE:-0}" = "1" ] && echo "--trace reference/comparison/fixtures/p2/trace_${tag}.txt" ) || fail=1
done <<< "$CFGS"
[ $fail -eq 0 ] && echo "P2 ENGINE: ALL CONFIGS PASSED" || { echo "P2 ENGINE: FAILURES"; exit 1; }
