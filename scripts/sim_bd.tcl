set root [file normalize [file join [file dirname [info script]] ..]]
file delete -force [file join $root reports bd_boot_result.txt]
set project [file join $root vivado rv32_zynq.xpr]
if {[info exists ::env(RV32_PROJECT_DIR)]} {set project [file join [file normalize $::env(RV32_PROJECT_DIR)] rv32_zynq.xpr]}
open_project $project
foreach f {tb_core.vhd tb_axi.vhd tb_bd_boot.vhd} {
  set path [file join $root sim $f]
  if {[llength [get_files -quiet $path]]==0} {add_files -fileset sim_1 -norecurse $path}
  set_property file_type {VHDL 2008} [get_files $path]
}
set_property top tb_bd_boot [get_filesets sim_1]
set_property xsim.elaborate.debug_level all [get_filesets sim_1]
set_property xsim.simulate.runtime 0ns [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation -mode behavioral
# Test fixture for fabric clocks after a hypothetical FSBL has initialized PS.
# Neither the PS DDR controller nor the FSBL is verified by this simulation.
add_force /tb_bd_boot/dut/riscv_soc_i/zynq_ps_FCLK_CLK0 {0 0ns} {1 10ns} -repeat_every 20ns
add_force /tb_bd_boot/dut/riscv_soc_i/zynq_ps_FCLK_RESET0_N {0 0ns} {1 200ns}
run 51us
set prefix /tb_bd_boot/dut/riscv_soc_i
set fault_pc [get_value -radix hex $prefix/NLW_cpu_fault_pc_UNCONNECTED]
set fault_cause [get_value -radix hex $prefix/NLW_cpu_fault_cause_UNCONNECTED]
if {$fault_pc ne "0001000c" || $fault_cause ne "00000003"} {error "BD boot fault at $fault_pc cause $fault_cause"}
set retired [get_value -radix unsigned $prefix/NLW_cpu_instret_UNCONNECTED]
if {$retired != 3} {error "BD boot retired $retired instructions, expected 3"}
set reg3 [get_value -radix unsigned $prefix/NLW_cpu_retire_data_UNCONNECTED]
if {$reg3 != 17} {error "BD boot x3=$reg3, expected 17"}
set log [open [file join $root reports bd_boot_result.txt] w]
puts $log "BD_BOOT_PASS instret=$retired x3=$reg3 fault_pc=$fault_pc cause=$fault_cause; fabric clock/reset forced; DDR not exercised"
close $log
close_sim
set_property top tb_core [get_filesets sim_1]
close_project
