# Vivado 2024.2: place and route the saved project after scripts/synth.tcl.
# Reports routed utilization and timing. scripts/bitstream.tcl then writes the
# bitstream (all ports are pinned: constraints/ethernet.xdc, console.xdc).
set root [file normalize [file join [file dirname [info script]] ..]]
set project [file join $root vivado rv32_zynq.xpr]
set prefix ""
if {[info exists ::env(RV32_PROJECT_DIR)]} {
  set project [file join [file normalize $::env(RV32_PROJECT_DIR)] rv32_zynq.xpr]
  set prefix "alt_"
}
open_project $project
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {error "Run scripts/synth.tcl first"}
reset_run impl_1
# Timing-driven placement plus physical optimization after routing: the
# out-of-order core closes 50 MHz only with the extra effort.
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
launch_runs impl_1 -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {error "Implementation failed"}
open_run impl_1
report_utilization -file [file join $root reports ${prefix}routed_utilization.rpt]
report_utilization -hierarchical -file [file join $root reports ${prefix}routed_hierarchy.rpt]
report_timing_summary -max_paths 10 -report_unconstrained -file [file join $root reports ${prefix}routed_timing.rpt]
report_route_status -file [file join $root reports ${prefix}route_status.rpt]
report_drc -file [file join $root reports ${prefix}routed_drc.rpt]
close_project
