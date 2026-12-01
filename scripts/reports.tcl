set root [file normalize [file join [file dirname [info script]] ..]]
open_project [file join $root vivado rv32_zynq.xpr]
open_run synth_1
report_utilization -hierarchical -file [file join $root reports synthesis_utilization.rpt]
report_timing_summary -report_unconstrained -file [file join $root reports synthesis_timing.rpt]
report_drc -file [file join $root reports synthesis_drc.rpt]
close_project
