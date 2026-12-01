# Vivado 2024.2: write the bitstream for the routed saved project after
# scripts/implement.tcl, and export it (plus the hardware handoff .xsa) to
# bitstream/. Writes files only; nothing is programmed.
set root [file normalize [file join [file dirname [info script]] ..]]
# RV32_PROJECT_DIR / RV32_BITSTREAM_DIR select another project copy and output
# directory (e.g. the RV32_HW_BRINGUP board variant); reports get an alt_ prefix.
set project [file join $root vivado rv32_zynq.xpr]
set out [file join $root bitstream]
set prefix ""
if {[info exists ::env(RV32_PROJECT_DIR)]} {
  set project [file join [file normalize $::env(RV32_PROJECT_DIR)] rv32_zynq.xpr]
  set prefix "alt_"
}
if {[info exists ::env(RV32_BITSTREAM_DIR)]} {set out [file normalize $::env(RV32_BITSTREAM_DIR)]}
open_project $project
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {error "Run scripts/implement.tcl first"}
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
set bit [glob -nocomplain [file join [get_property DIRECTORY [get_runs impl_1]] *.bit]]
if {[llength $bit] != 1} {error "Bitstream not written"}
file mkdir $out
file copy -force [lindex $bit 0] [file join $out riscv_soc_wrapper.bit]
open_run impl_1
report_drc -file [file join $root reports ${prefix}bitstream_drc.rpt]
write_hw_platform -fixed -include_bit -force [file join $out riscv_soc.xsa]
close_project
puts "BITSTREAM_PASS [file join $out riscv_soc_wrapper.bit]"
