# XSim wave setup for tb_eth (rv32_eth_mac unit bench). Used by
# scripts/view_eth.ps1: opens a wave window, groups the bus, both MII
# directions and MAC internals, then runs the whole bench (ETH_PASS ~774 us).
create_wave_config "Ethernet MAC"
log_wave -recursive /tb_eth
proc grp {name signals {radix hex}} {
  set g [add_wave_group $name]
  foreach s $signals {add_wave -into $g -radix $radix $s}
}
grp "CPU bus (register/buffer port)" {
  /tb_eth/clk /tb_eth/resetn /tb_eth/req_valid /tb_eth/req_write /tb_eth/req_addr
  /tb_eth/req_wdata /tb_eth/req_wstrb /tb_eth/req_ready /tb_eth/req_rdata /tb_eth/irq}
grp "MII transmit (to PHY)" {
  /tb_eth/tx_clk /tb_eth/tx_en /tb_eth/txd
  /tb_eth/dut/tx_state /tb_eth/dut/tx_slot /tb_eth/dut/tx_length /tb_eth/dut/tx_index
  /tb_eth/dut/tx_phase /tb_eth/dut/tx_count /tb_eth/dut/tx_crc /tb_eth/dut/tx_fcs /tb_eth/tx_frames}
grp "MII receive (from PHY)" {
  /tb_eth/rx_clk /tb_eth/rx_dv /tb_eth/rxd
  /tb_eth/dut/rx_state /tb_eth/dut/rx_count /tb_eth/dut/rx_crc
  /tb_eth/dut/rx_we /tb_eth/dut/rx_waddr /tb_eth/dut/rx_lane /tb_eth/dut/rx_byte}
grp "Slot queues (clock-domain crossing)" {
  /tb_eth/dut/rx_wbin /tb_eth/dut/rx_rbin /tb_eth/dut/available /tb_eth/dut/rx_lengths
  /tb_eth/dut/tx_wbin /tb_eth/dut/tx_rbin /tb_eth/dut/tx_level /tb_eth/dut/tx_full}
grp "Events and counters" {
  /tb_eth/dut/writer_enable /tb_eth/dut/reader_enable /tb_eth/dut/reader_pending
  /tb_eth/dut/writer_errors /tb_eth/dut/crc_errors} unsigned
run all
