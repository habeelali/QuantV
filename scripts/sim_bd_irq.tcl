set root [file normalize [file join [file dirname [info script]] ..]]
file delete -force [file join $root reports bd_irq_result.txt]
set project [file join $root vivado rv32_zynq.xpr]
if {[info exists ::env(RV32_PROJECT_DIR)]} {set project [file join [file normalize $::env(RV32_PROJECT_DIR)] rv32_zynq.xpr]}
open_project $project
set_property top tb_bd_interrupts [get_filesets sim_1]
set_property xsim.elaborate.debug_level all [get_filesets sim_1]
set_property xsim.simulate.runtime 0ns [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation -mode behavioral
set prefix /tb_bd_interrupts/fixture/dut/riscv_soc_i
add_force $prefix/zynq_ps_FCLK_CLK0 {0 0ns} {1 10ns} -repeat_every 20ns
add_force $prefix/zynq_ps_FCLK_RESET0_N {0 0ns} {1 200ns}
run 500us
set f [open [file join $root build privilege interrupts_bd_pass_pc.txt] r]
set expected_pc [string trim [read $f]]
close $f
set actual_pc [get_value -radix unsigned $prefix/NLW_cpu_retire_pc_UNCONNECTED]
set retired [get_value -radix unsigned $prefix/NLW_cpu_instret_UNCONNECTED]
if {$actual_pc != $expected_pc} {
  set fault [get_value -radix hex $prefix/NLW_cpu_fault_cause_UNCONNECTED]
  error "BD IRQ failed: retired PC=$actual_pc expected=$expected_pc fault=$fault"
}
run 10us
if {[get_value -radix unsigned $prefix/NLW_cpu_retire_pc_UNCONNECTED] != $expected_pc} {error "BD IRQ pass loop unstable"}
set f [open [file join $root reports bd_irq_result.txt] w]
puts $f "BD_IRQ_PASS real CPU/cache/AXI/CLINT/PLIC/UART16550; M software/timer/external and delegated S external handlers completed; retired=$retired; DDR not exercised"
close $f
close_sim
close_project
