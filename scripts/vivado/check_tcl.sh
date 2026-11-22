#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
cat > "$tmp/stub.tcl" <<'STUB'
foreach c {read_verilog read_xdc synth_design write_checkpoint report_utilization report_timing_summary
           opt_design place_design route_design report_timing report_clock_utilization report_power} {
    proc $c {args} "puts \"STUB $c \$args\""
}
proc version {args} {return stub}
set ::env(OUT_DIR) $::env(STUB_OUT)
source scripts/vivado/synth_impl.tcl
STUB
STUB_OUT="$tmp/out" CLK_PERIOD_NS=8 tclsh "$tmp/stub.tcl" | tail -12
echo "tcl dry-run OK (Phase I flow)"
sed 's#scripts/vivado/synth_impl.tcl#scripts/vivado/synth_impl_p2.tcl#' "$tmp/stub.tcl" > "$tmp/stub2.tcl"
DESIGN=p2_top NUM_BANKS=2 STUB_OUT="$tmp/out2" tclsh "$tmp/stub2.tcl" | tail -6
DESIGN=p2_engine M=8 N=8 K=8 PIPE=1 STUB_OUT="$tmp/out3" tclsh "$tmp/stub2.tcl" | grep "synth_design"
echo "tcl dry-run OK (Phase II flow, both designs)"
