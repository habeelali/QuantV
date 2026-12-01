set root [file normalize [file join [file dirname [info script]] ..]]
set project [file join $root vivado rv32_zynq.xpr]
set prefix ""
if {[info exists ::env(RV32_PROJECT_DIR)]} {
  set project [file join [file normalize $::env(RV32_PROJECT_DIR)] rv32_zynq.xpr]
  set prefix "alt_"
}
open_project $project
# Vivado module-reference DCPs can remain cached after editing their VHDL.
# Refresh module products and explicitly reset custom OOC runs before top synthesis.
open_bd_design [get_files riscv_soc.bd]
set module_cells {cpu instruction_cache data_cache memory_arbiter axi_master clint plic}
if {[info exists ::env(RV32_REFRESH_MODULES)]} {set module_cells $::env(RV32_REFRESH_MODULES)}
foreach cell $module_cells {
  # A refresh that Vivado treats as an upgrade can reset the cell to its VHDL
  # generic defaults: save the configuration and apply it again afterwards.
  set saved {}
  foreach p [list_property [get_bd_cells $cell] CONFIG.*] {
    lappend saved $p [get_property $p [get_bd_cells $cell]]
  }
  update_module_reference [get_ips riscv_soc_${cell}_0]
  foreach {p v} $saved {
    if {[get_property $p [get_bd_cells $cell]] ne $v} {catch {set_property $p $v [get_bd_cells $cell]}}
  }
}
# The board and Linux images need the privileged Sv32 core: never build without it.
if {[info exists ::env(RV32_HW_BRINGUP)] && $::env(RV32_HW_BRINGUP) eq "1"} {
  foreach {p v} {CONFIG.PRIVILEGED_ENABLE true CONFIG.MMU_ENABLE true} {
    if {[get_property $p [get_bd_cells cpu]] ne $v} {error "cpu $p is [get_property $p [get_bd_cells cpu]], expected $v"}
  }
}
validate_bd_design
save_bd_design
generate_target all [get_files riscv_soc.bd]
set plic_runs [get_runs -quiet riscv_soc_plic_0_synth_1]
if {[llength $plic_runs]} {reset_run $plic_runs}
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {error "Synthesis failed"}
open_run synth_1
report_utilization -hierarchical -file [file join $root reports ${prefix}synthesis_utilization.rpt] -force
report_timing_summary -report_unconstrained -file [file join $root reports ${prefix}synthesis_timing.rpt]
report_drc -file [file join $root reports ${prefix}synthesis_drc.rpt]
close_project
