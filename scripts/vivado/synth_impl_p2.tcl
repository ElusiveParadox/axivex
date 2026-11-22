# AXIVEX Phase II Vivado synthesis + implementation (configurable).
#
# Usage (Vivado Basic on a supported Windows/Linux machine; NOT executed in the Phase II development
# environment, which had no Vivado - the reports/vivado_p2 directory is therefore empty until you run it):
#   vivado -mode batch -source scripts/vivado/synth_impl_p2.tcl
# Environment variables (all optional):
#   DESIGN         p2_top (default, narrow handshake interface) | p2_engine (packed interface, out-of-context)
#   PART           target device                (default xc7a35tcpg236-1; a reference part, not a board)
#   M N K          array / reduction dimensions (default 4 4 4)
#   DATA_W ACC_W   operand / accumulator width  (default 8 32)
#   PIPE           0|1 registered scheduler     (default 0)
#   NUM_BANKS      1|2 input banks (p2_top)     (default 2)
#   QUANT_EN       0|1 requantiser (p2_top)     (default 1)
#   CLK_PERIOD_NS  clock period                 (default 10.0 -> illustrative 100 MHz target, not a result)
#   OUT_DIR        report directory             (default reports/vivado_p2/<tag>)
#   RUN_IMPL       1 = also place/route         (default 1)
#   OOC            1 = out-of-context synthesis (default 1; set 0 only with a pin-constrained wrapper)
# Nothing in this script pre-fills any number; reports exist only after the tool runs.

proc env_or {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
    return $default
}

set design  [env_or DESIGN p2_top]
set part    [env_or PART xc7a35tcpg236-1]
set M       [env_or M 4]
set N       [env_or N 4]
set K       [env_or K 4]
set DW      [env_or DATA_W 8]
set AW      [env_or ACC_W 32]
set PIPE    [env_or PIPE 0]
set NB      [env_or NUM_BANKS 2]
set QE      [env_or QUANT_EN 1]
set period  [env_or CLK_PERIOD_NS 10.0]
set run_impl [env_or RUN_IMPL 1]
set ooc     [env_or OOC 1]

switch -- $design {
    p2_top    { set top axivex2_top;    set generics [list -generic M=$M -generic N=$N -generic K=$K -generic DATA_W=$DW -generic ACC_W=$AW -generic PIPE=$PIPE -generic NUM_BANKS=$NB -generic QUANT_EN=$QE] }
    p2_engine { set top axivex2_engine; set generics [list -generic M=$M -generic N=$N -generic K=$K -generic DATA_W=$DW -generic ACC_W=$AW -generic PIPE=$PIPE] }
    default   { error "DESIGN must be p2_top or p2_engine" }
}
set tag "${design}_${M}x${N}x${K}_d${DW}a${AW}_p${PIPE}_b${NB}"
set out_dir [env_or OUT_DIR "reports/vivado_p2/$tag"]
file mkdir $out_dir

set rtl [list \
    rtl/mac_unit.v rtl/array_controller.v \
    rtl/phase2/axivex2_pe.v rtl/phase2/axivex2_array.v rtl/phase2/axivex2_sched.v \
    rtl/phase2/axivex2_engine.v rtl/phase2/axivex2_quant.v rtl/phase2/axivex2_top.v]
foreach f $rtl { read_verilog $f }

set xdc "$out_dir/clock.xdc"
set fh [open $xdc w]
puts $fh "create_clock -name sys_clk -period $period \[get_ports clk\]"
close $fh
read_xdc $xdc

set synth_args [list -top $top -part $part]
if {$ooc} { lappend synth_args -mode out_of_context }
synth_design {*}$synth_args {*}$generics
write_checkpoint -force $out_dir/post_synth.dcp
report_utilization    -file $out_dir/utilization_synth.rpt
report_timing_summary -file $out_dir/timing_synth.rpt

if {$run_impl} {
    opt_design
    place_design
    route_design
    write_checkpoint -force $out_dir/post_route.dcp
    report_utilization       -file $out_dir/utilization_impl.rpt
    report_utilization       -hierarchical -file $out_dir/utilization_impl_hier.rpt
    report_timing_summary    -file $out_dir/timing_impl.rpt
    report_timing -max_paths 10 -sort_by slack -file $out_dir/critical_paths.rpt
    report_clock_utilization -file $out_dir/clock_utilization.rpt
    report_power             -file $out_dir/power_estimate.rpt
}

set fh [open $out_dir/run_info.txt w]
puts $fh "vivado_version: [version -short]"
puts $fh "design: $design ($top) generics: $generics"
puts $fh "part: $part"
puts $fh "clock_period_ns: $period (constraint, not a measured result)"
puts $fh "date: [clock format [clock seconds] -format %Y-%m-%d]"
close $fh
puts "AXIVEX Phase II Vivado flow finished; reports in $out_dir"
