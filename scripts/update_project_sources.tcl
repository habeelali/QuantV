set root [file normalize [file join [file dirname [info script]] ..]]
set project [file join $root vivado rv32_zynq.xpr]
if {[info exists ::env(RV32_PROJECT_DIR)]} {
  set project [file join [file normalize $::env(RV32_PROJECT_DIR)] rv32_zynq.xpr]
}
open_project $project
set source [file join $root rtl rv32_native_soc.vhd]
if {[llength [get_files -quiet $source]]==0} {add_files -norecurse $source}
set_property file_type {VHDL 2008} [get_files $source]
set source [file join $root sim tb_boot.vhd]
if {[llength [get_files -quiet $source]]==0} {add_files -fileset sim_1 -norecurse $source}
set_property file_type {VHDL 2008} [get_files $source]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
close_project
