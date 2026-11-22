#!/usr/bin/env bash
# Requantizer: (a) exhaustive over every input for a small width, (b) directed + random for 32 -> 8 bit.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/p2
python3 - <<'PY'
import random, sys
sys.path.insert(0, "reference")
import p2_model as pm
def w(path, in_w, out_w, sh_w, xs):
    with open(path, "w") as f:
        for x in xs:
            for s in range(1 << sh_w):
                for relu in (0, 1):
                    f.write(f"{x} {s} {relu} {pm.requant(x, s, relu, out_w)}\n")
# exhaustive: 12-bit inputs, 4-bit output, shifts 0..15
w("build/p2/quant_small.txt", 12, 4, 4, range(-2048, 2048))
rng = random.Random(20261121)
edges = {0, 1, -1, 2**31 - 1, -2**31, 127, 128, -128, -129, 255, 256, 2**30, -2**30}
for s in range(32):
    for d in (-2, -1, 0, 1, 2):
        edges.add((127 << s) + d if s < 24 else 127 + d)
        edges.add((-128 << s) + d if s < 24 else -128 + d)
        edges.add((1 << max(s - 1, 0)) + d)
edges = {max(-2**31, min(2**31 - 1, e)) for e in edges}
xs = sorted(edges) + [rng.randint(-2**31, 2**31 - 1) for _ in range(1500)]
w("build/p2/quant_wide.txt", 32, 8, 5, xs)
PY
fail=0
if [ "${FIXTURES:-0}" = "1" ]; then
  mkdir -p reference/comparison/fixtures/p2
  awk 'NR % 40 == 1' build/p2/quant_wide.txt > reference/comparison/fixtures/p2/quant_wide_sample.txt
fi
iverilog -g2012 -Wall -Ptb_axivex2_quant.IN_W=12 -Ptb_axivex2_quant.OUT_W=4 -Ptb_axivex2_quant.SH_W=4 \
  -o build/p2/quant_small.out rtl/phase2/axivex2_quant.v tb/phase2/tb_axivex2_quant.sv
vvp build/p2/quant_small.out +VEC=build/p2/quant_small.txt | tee build/p2/quant_small.log | grep -E "checks|TEST_RESULT"
grep -q "TEST_RESULT: PASS" build/p2/quant_small.log || fail=1
iverilog -g2012 -Wall -o build/p2/quant_wide.out rtl/phase2/axivex2_quant.v tb/phase2/tb_axivex2_quant.sv
vvp build/p2/quant_wide.out +VEC=build/p2/quant_wide.txt | tee build/p2/quant_wide.log | grep -E "checks|TEST_RESULT"
grep -q "TEST_RESULT: PASS" build/p2/quant_wide.log || fail=1
[ $fail -eq 0 ] && echo "P2 QUANT: PASSED" || { echo "P2 QUANT: FAILED"; exit 1; }
