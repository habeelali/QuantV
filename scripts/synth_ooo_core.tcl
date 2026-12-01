# Out-of-context synthesis of the board CPU only (fast LUT/timing estimate):
#   vivado -mode batch -source scripts/synth_ooo_core.tcl
set root [file normalize [file join [file dirname [info script]] ..]]
set top rv32_ooo_core
foreach f {rv32_pkg rv32_alu rv32_predictor rv32_muldiv rv32_atomic rv32_csr rv32_pmp rv32_mmu rv32_mem_mux2} {
  read_vhdl -vhdl2008 [file join $root rtl $f.vhd]
}
read_vhdl -vhdl2008 [file join $root rtl $top.vhd]
synth_design -top $top -part xc7z010clg400-1 -mode out_of_context -flatten_hierarchy none \
  -generic PRIVILEGED_ENABLE=true -generic MMU_ENABLE=true -generic TLB_BITS=3
create_clock -period 20.000 -name clk [get_ports clk]
report_utilization -file [file join $root reports ${top}_ooc_utilization.rpt]
report_utilization -hierarchical -file [file join $root reports ${top}_ooc_hierarchy.rpt]
report_timing_summary -file [file join $root reports ${top}_ooc_timing.rpt]
puts "OOC_DONE $top"
