#!/usr/bin/env bash
# Verilator -Wall lint of all Phase II RTL over many parameter sets, plus negative tests:
# illegal parameter combinations must be REJECTED at elaboration (generate-time $error).
# (Icarus Verilog does not enforce generate-time $error; Verilator, Yosys and Vivado do.)
set -uo pipefail
cd "$(dirname "$0")/.."
B="rtl/mac_unit.v rtl/array_controller.v"
P="rtl/phase2/axivex2_pe.v rtl/phase2/axivex2_array.v rtl/phase2/axivex2_sched.v rtl/phase2/axivex2_engine.v rtl/phase2/axivex2_quant.v rtl/phase2/axivex2_top.v"
fail=0
ok() { # top, params...
  top=$1; shift
  if verilator --lint-only -Wall --top-module "$top" "$@" $B $P rtl/phase2/baseline_single_mac.v > build/p2/lint.tmp 2>&1; then echo "  lint ok   $top $*"; else echo "  LINT FAIL $top $*"; head -15 build/p2/lint.tmp; fail=1; fi
}
bad() { # must fail
  top=$1; shift
  if verilator --lint-only -Wall --top-module "$top" "$@" $B $P rtl/phase2/baseline_single_mac.v > build/p2/lint.tmp 2>&1; then echo "  NEGATIVE TEST FAILED (accepted): $top $*"; fail=1; else echo "  rejected  $top $* (as required)"; fi
}
mkdir -p build/p2
ok axivex2_pe
ok axivex2_quant
ok axivex2_quant -GOUT_W=4 -GIN_W=12 -GSH_W=4
ok baseline_single_mac
ok baseline_single_mac -GM=2 -GN=3 -GK=5
for cfg in "-GM=1 -GN=1 -GK=1" "-GM=2 -GN=2 -GK=2" "-GM=3 -GN=3 -GK=3" "-GM=4 -GN=4 -GK=4" "-GM=4 -GN=4 -GK=4 -GPIPE=1" \
           "-GM=2 -GN=3 -GK=5" "-GM=5 -GN=2 -GK=3 -GPIPE=1" "-GM=8 -GN=8 -GK=8" "-GM=4 -GN=4 -GK=4 -GDATA_W=4 -GACC_W=10" \
           "-GM=4 -GN=4 -GK=4 -GDATA_W=16 -GACC_W=40"; do
  ok axivex2_engine $cfg
done
for cfg in "" "-GPIPE=1" "-GNUM_BANKS=1" "-GM=3 -GN=3 -GK=3" "-GM=2 -GN=3 -GK=5 -GPIPE=1" "-GQUANT_EN=0" "-GM=8 -GN=8 -GK=8 -GPIPE=1"; do
  ok axivex2_top $cfg
done
bad axivex2_engine -GACC_W=17
bad axivex2_engine -GDATA_W=8 -GK=8 -GACC_W=18
bad axivex2_engine -GM=0
bad axivex2_engine -GPIPE=2
bad axivex2_engine -GDATA_W=1
bad baseline_single_mac -GACC_W=17
bad axivex2_top -GNUM_BANKS=3
bad axivex2_top -GACC_W=17
bad axivex2_quant -GOUT_W=1
bad axivex2_quant -GOUT_W=40
[ $fail -eq 0 ] && echo "P2 LINT: PASSED" || { echo "P2 LINT: FAILED"; exit 1; }
