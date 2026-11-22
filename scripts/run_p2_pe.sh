#!/usr/bin/env bash
# PE unit tests: (1) the unchanged Phase I PE testbench, retargeted to axivex2_pe by renaming the
# instantiated module (the Phase II PE is a drop-in replacement), (2) Phase II extra checks.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/p2
sed 's/processing_element #/axivex2_pe #/; s/tb_processing_element/tb_p1_pe_on_axivex2_pe/g' tb/tb_processing_element.sv > build/p2/tb_p1_pe_on_axivex2_pe.sv
iverilog -g2012 -Wall -o build/p2/pe_p1tb.out rtl/mac_unit.v rtl/phase2/axivex2_pe.v build/p2/tb_p1_pe_on_axivex2_pe.sv
vvp build/p2/pe_p1tb.out | tee build/p2/pe_p1tb.log | grep -E "checks|TEST_RESULT" 
grep -q "TEST_RESULT: PASS" build/p2/pe_p1tb.log
iverilog -g2012 -Wall -o build/p2/pe_extra.out rtl/mac_unit.v rtl/phase2/axivex2_pe.v tb/phase2/tb_axivex2_pe_extra.sv
vvp build/p2/pe_extra.out | tee build/p2/pe_extra.log | grep -E "checks|TEST_RESULT"
grep -q "TEST_RESULT: PASS" build/p2/pe_extra.log
echo "P2 PE: PASSED"
