# MII to the Zynq-7010 IP101GA PHY (rtl/rv32_eth_mac.vhd). 100 Mbit/s: the PHY
# drives both 25 MHz clocks (2.5 MHz at 10 Mbit/s).
#
# Package pins come from the board vendor reference XDC (ENET0 nets routed to
# PL bank 34) and the schematic's U24 wiring. Tested on the EBAZ4205. The community Zynq-7010 projects (KeitetsuWorks/guido57,
# third_party/ebaz4205-keitetsu/ebaz4205.xdc) use the same pins, plus MDC W15 /
# MDIO Y14 (left unused here: the PHY autonegotiates from its straps) and a
# 25 MHz PS FCLK3 reference on U18 for boards without crystal Y3.
set_property -dict {PACKAGE_PIN U18 IOSTANDARD LVCMOS33} [get_ports FCLK_CLK3_0]
set_property -dict {PACKAGE_PIN U14 IOSTANDARD LVCMOS33} [get_ports mii_rx_clk_0]
set_property -dict {PACKAGE_PIN U15 IOSTANDARD LVCMOS33} [get_ports mii_tx_clk_0]
set_property -dict {PACKAGE_PIN W16 IOSTANDARD LVCMOS33} [get_ports mii_rx_dv_0]
set_property -dict {PACKAGE_PIN Y16 IOSTANDARD LVCMOS33} [get_ports {mii_rxd_0[0]}]
set_property -dict {PACKAGE_PIN V16 IOSTANDARD LVCMOS33} [get_ports {mii_rxd_0[1]}]
set_property -dict {PACKAGE_PIN V17 IOSTANDARD LVCMOS33} [get_ports {mii_rxd_0[2]}]
set_property -dict {PACKAGE_PIN Y17 IOSTANDARD LVCMOS33} [get_ports {mii_rxd_0[3]}]
set_property -dict {PACKAGE_PIN W19 IOSTANDARD LVCMOS33} [get_ports mii_tx_en_0]
set_property -dict {PACKAGE_PIN W18 IOSTANDARD LVCMOS33} [get_ports {mii_txd_0[0]}]
set_property -dict {PACKAGE_PIN Y18 IOSTANDARD LVCMOS33} [get_ports {mii_txd_0[1]}]
set_property -dict {PACKAGE_PIN V18 IOSTANDARD LVCMOS33} [get_ports {mii_txd_0[2]}]
set_property -dict {PACKAGE_PIN Y19 IOSTANDARD LVCMOS33} [get_ports {mii_txd_0[3]}]

# RX_CLK (U14) is the P side of a clock-capable pair; TX_CLK (U15) is its N
# side, which cannot drive a global buffer directly. At 25 MHz the short
# fabric route to the BUFG is acceptable and is covered by the I/O timing below.
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets mii_tx_clk_0_IBUF]
create_clock -name mii_rx_clk -period 40.000 [get_ports mii_rx_clk_0]
create_clock -name mii_tx_clk -period 40.000 [get_ports mii_tx_clk_0]
# IEEE 802.3 clause 22 MII: RXD/RX_DV valid 10 ns before to 10 ns after
# RX_CLK rises; TXD/TX_EN sampled by the PHY 15 ns before to 0 ns after TX_CLK.
set_input_delay -clock mii_rx_clk -max 30.000 [get_ports {mii_rx_dv_0 mii_rxd_0[*]}]
set_input_delay -clock mii_rx_clk -min 10.000 [get_ports {mii_rx_dv_0 mii_rxd_0[*]}]
set_output_delay -clock mii_tx_clk -max 15.000 [get_ports {mii_tx_en_0 mii_txd_0[*]}]
set_output_delay -clock mii_tx_clk -min 0.000 [get_ports {mii_tx_en_0 mii_txd_0[*]}]
set_property IOB TRUE [get_ports {mii_tx_en_0 mii_txd_0[*] mii_rx_dv_0 mii_rxd_0[*]}]

# The MAC crosses domains only through 2-flop synchronized Gray pointers and
# toggles; slot lengths/indices are written before the pointer that publishes
# them and stay stable until it returns.
set_clock_groups -asynchronous -group [get_clocks -include_generated_clocks clk_fpga_0] \
  -group [get_clocks mii_rx_clk] -group [get_clocks mii_tx_clk]
# The PHY reference clock is forwarded as-is; nothing is timed against it.
set_false_path -to [get_ports FCLK_CLK3_0]
