# AXIVEX build/test entry points (Phase I and Phase II)
SHELL := /bin/bash
IVERILOG ?= iverilog
VVP      ?= vvp
RTL      := rtl/mac_unit.v rtl/processing_element.v rtl/systolic_array_4x4.v rtl/input_buffers.v \
            rtl/skew_scheduler.v rtl/array_controller.v rtl/output_buffer.v \
            rtl/matrix_data_interface.v rtl/axivex_top.v
VEC      := reference/test_vectors
BUILD    := build
IFLAGS   := -g2012 -Wall

P2RTL    := rtl/mac_unit.v rtl/array_controller.v rtl/phase2/axivex2_pe.v rtl/phase2/axivex2_array.v \
            rtl/phase2/axivex2_sched.v rtl/phase2/axivex2_engine.v rtl/phase2/axivex2_quant.v rtl/phase2/axivex2_top.v

.PHONY: test-p1 test-p2 test-p2-python test-p2-pe test-p2-engine test-p2-baseline test-p2-quant test-p2-top lint-p2 mutation-p2 bench-p2 synth-p2 \
        vectors-p2 fixtures-p2 test-twin wave-p2 fixtures all test test-mac test-pe test-outbuf mutation test-array test-top test-random test-python vectors lint wave synth bench clean

all: test

$(BUILD):
	mkdir -p $(BUILD) reports/waveforms reports/benchmarks

vectors:
	python3 reference/matrix_model.py

# Phase I regression (unchanged) + Phase II regression
test: test-p1 test-p2
	@echo "=== make test: ALL PASSED (Phase I + Phase II) ==="

test-p1: test-python test-mac test-pe test-outbuf test-array test-top test-random lint
	@echo "=== Phase I regression: ALL PASSED ==="

test-p2: test-p2-python test-p2-pe test-p2-engine test-p2-baseline test-p2-quant test-p2-top lint-p2
	@echo "=== Phase II regression: ALL PASSED ==="

test-p2-python:
	cd reference && python3 -m unittest -q test_p2_model

vectors-p2:
	python3 reference/p2_model.py

test-p2-pe:
	bash scripts/run_p2_pe.sh

# 14 geometry/precision/pipeline configurations, reset-in-every-state, busy launch, fault injection
test-p2-engine:
	OPTS="+SCEN" bash scripts/run_p2_engine.sh
	OPTS="+SCEN +GAPS" bash scripts/run_p2_engine.sh | tail -1

test-p2-baseline:
	bash scripts/run_p2_baseline.sh

test-p2-quant:
	bash scripts/run_p2_quant.sh

# handshake top: streaming, random stalls, shuffled/rewritten writes, error + reset scenarios, python log verification
test-p2-top:
	bash scripts/run_p2_top.sh

lint-p2:
	bash scripts/run_p2_lint.sh

mutation-p2:
	python3 scripts/mutation_test_p2.py

bench-p2:
	python3 scripts/perf_p2.py

synth-p2:
	python3 scripts/synth_sweep_p2.py

# refresh the committed RTL fixtures that the Digital Twin tests replay
fixtures-p2:
	rm -rf reference/comparison/fixtures/p2
	TRACE=1 TRACE_N=4 bash scripts/run_p2_engine.sh | tail -1
	FIXTURES=1 bash scripts/run_p2_baseline.sh | tail -1
	FIXTURES=1 bash scripts/run_p2_quant.sh | tail -1
	LOGS=1 ONLY="0 1 2 3 5 6 7 8 9" bash scripts/run_p2_top.sh | tail -1

wave-p2:
	mkdir -p reports/waveforms build/p2
	$(IVERILOG) $(IFLAGS) -o build/p2/top_wave.out $(P2RTL) tb/phase2/tb_axivex2_top.sv
	$(VVP) build/p2/top_wave.out +VEC=reference/test_vectors/p2/M4_N4_K4_D8_A32_P0.txt +NJOBS=4 +VCD=reports/waveforms/axivex2_top_stream.vcd | tail -2
	@echo "open with: gtkwave reports/waveforms/axivex2_top_stream.vcd"

test-twin:
	cd digital-twin && npm run test

test-python:
	cd reference && python3 -m unittest -q test_matrix_model

test-mac: | $(BUILD)
	$(IVERILOG) $(IFLAGS) -o $(BUILD)/mac.out rtl/mac_unit.v tb/tb_mac_unit.sv
	$(VVP) $(BUILD)/mac.out | tee $(BUILD)/mac.log | grep -q "TEST_RESULT: PASS" && tail -3 $(BUILD)/mac.log | head -2

test-pe: | $(BUILD)
	$(IVERILOG) $(IFLAGS) -o $(BUILD)/pe.out rtl/mac_unit.v rtl/processing_element.v tb/tb_processing_element.sv
	$(VVP) $(BUILD)/pe.out | tee $(BUILD)/pe.log | grep -q "TEST_RESULT: PASS" && tail -3 $(BUILD)/pe.log | head -2

test-outbuf: | $(BUILD)
	$(IVERILOG) $(IFLAGS) -o $(BUILD)/outbuf.out rtl/output_buffer.v tb/tb_output_buffer.sv
	$(VVP) $(BUILD)/outbuf.out | tee $(BUILD)/outbuf.log | grep -q "TEST_RESULT: PASS" && tail -3 $(BUILD)/outbuf.log | head -2

test-array: | $(BUILD)
	$(IVERILOG) $(IFLAGS) -o $(BUILD)/array.out rtl/mac_unit.v rtl/processing_element.v rtl/systolic_array_4x4.v tb/tb_systolic_array.sv
	$(VVP) $(BUILD)/array.out | tee $(BUILD)/array.log | grep -q "TEST_RESULT: PASS" && tail -3 $(BUILD)/array.log | head -2

# directed vectors + scenarios (reset, busy, back-to-back, held start); cross-checked in Python
test-top: | $(BUILD)
	$(IVERILOG) $(IFLAGS) -o $(BUILD)/top.out $(RTL) tb/tb_axivex_top.sv
	$(VVP) $(BUILD)/top.out +VEC=$(VEC)/directed.txt +OUT=$(BUILD)/directed_rtl.txt \
	    +SCEN | tee $(BUILD)/top_scen.log | grep -E "tb_axivex_top:|TEST_RESULT|ERROR|FAIL"
	grep -q "TEST_RESULT: PASS" $(BUILD)/top_scen.log
	$(VVP) $(BUILD)/top.out +VEC=$(VEC)/directed.txt +OUT=$(BUILD)/directed_rtl.txt \
	    +TRACE=$(BUILD)/directed_trace.txt +TRACE_N=100 > $(BUILD)/top_dir.log
	grep -q "TEST_RESULT: PASS" $(BUILD)/top_dir.log
	python3 reference/comparison/compare_rtl.py --vec $(VEC)/directed.txt --rtl $(BUILD)/directed_rtl.txt \
	    --trace $(BUILD)/directed_trace.txt

# >= 100 seeded random transactions (seed recorded in $(VEC)/random_meta.json)
test-random: | $(BUILD)
	$(IVERILOG) $(IFLAGS) -o $(BUILD)/top.out $(RTL) tb/tb_axivex_top.sv
	$(VVP) $(BUILD)/top.out +VEC=$(VEC)/random.txt +OUT=$(BUILD)/random_rtl.txt | tee $(BUILD)/top_rand.log | grep -E "tb_axivex_top:|TEST_RESULT"
	grep -q "TEST_RESULT: PASS" $(BUILD)/top_rand.log
	python3 reference/comparison/compare_rtl.py --vec $(VEC)/random.txt --rtl $(BUILD)/random_rtl.txt
	@cat $(VEC)/random_meta.json; echo

lint:
	verilator --lint-only -Wall --top-module axivex_top $(RTL)
	@echo "verilator lint: clean"

# VCD for the first directed transaction set + GTKWave save file
wave: | $(BUILD)
	$(IVERILOG) $(IFLAGS) -o $(BUILD)/top.out $(RTL) tb/tb_axivex_top.sv
	$(VVP) $(BUILD)/top.out +VEC=$(VEC)/directed.txt +VCD=reports/waveforms/axivex_directed.vcd | tail -2
	@echo "open with: gtkwave reports/waveforms/axivex_directed.vcd reports/waveforms/axivex.gtkw"

synth:
	bash scripts/run_synthesis.sh

bench:
	python3 scripts/perf_report.py

clean:
	rm -rf $(BUILD)

# Refresh the committed RTL output used by the Digital Twin cross-validation tests
fixtures: test-top
	cp $(BUILD)/directed_rtl.txt reference/comparison/fixtures/rtl_directed_results.txt
	cp $(BUILD)/directed_trace.txt reference/comparison/fixtures/rtl_directed_trace.txt
	cp $(BUILD)/random_rtl.txt reference/comparison/fixtures/rtl_random_results.txt 2>/dev/null || true

mutation:
	python3 scripts/mutation_test.py
