set root [file normalize [file join [file dirname [info script]] ..]]
read_vhdl -vhdl2008 [file join $root rtl rv32_pkg.vhd]
read_vhdl -vhdl2008 [file join $root rtl rv32_cache.vhd]
synth_design -top rv32_cache -mode out_of_context -part xc7z010clg400-1
create_clock -period 20 [get_ports clk]
report_utilization -file [file join $root reports cache_ooc_utilization.rpt]
report_timing_summary -file [file join $root reports cache_ooc_timing.rpt]
