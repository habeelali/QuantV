# Out-of-context synthesis of the privileged/Sv32 CPU with both caches,
# CLINT and PLIC (rv32_native_soc). Unlike synth_ooo_core.tcl this includes the
# CPU -> TLB -> cache tag compare -> pipeline stall paths. Non-project, in-process.
set root [file normalize [file join [file dirname [info script]] ..]]
foreach name {rv32_pkg rv32_alu rv32_predictor rv32_cache rv32_muldiv rv32_atomic rv32_csr rv32_pmp rv32_mmu rv32_mem_mux2 rv32_ooo_core rv32_clint rv32_plic rv32_eth_mac rv32_native_soc} {
  read_vhdl -vhdl2008 [file join $root rtl $name.vhd]
}
synth_design -top rv32_native_soc -mode out_of_context -part xc7z010clg400-1
create_clock -period 20 [get_ports clk]
create_clock -name mii_rx_clk -period 40 [get_ports mii_rx_clk]
create_clock -name mii_tx_clk -period 40 [get_ports mii_tx_clk]
set_clock_groups -asynchronous -group clk -group mii_rx_clk -group mii_tx_clk
report_utilization -file [file join $root reports native_soc_utilization.rpt]
report_utilization -hierarchical -file [file join $root reports native_soc_hierarchy.rpt]
report_timing_summary -max_paths 10 -file [file join $root reports native_soc_timing.rpt]
