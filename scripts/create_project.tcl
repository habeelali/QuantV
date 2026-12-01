# Vivado 2024.2: regenerate an actual saved project and IP Integrator design.
# No programming, implementation, or bitstream generation is performed.
set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root vivado]
if {[info exists ::env(RV32_PROJECT_DIR)]} {set out [file normalize $::env(RV32_PROJECT_DIR)]}
create_project rv32_zynq $out -part xc7z010clg400-1 -force
set_property target_language VHDL [current_project]
set_property simulator_language Mixed [current_project]
set_property default_lib xil_defaultlib [current_project]
foreach f {rv32_pkg rv32_alu rv32_predictor rv32_cache rv32_muldiv rv32_atomic rv32_csr rv32_pmp rv32_mmu rv32_mem_mux2 rv32_ooo_core rv32_mem_arbiter rv32_axi_bridge rv32_axi_regs rv32_clint rv32_plic rv32_clint_axi rv32_plic_axi rv32_axi_native rv32_eth_mac rv32_fb_stream rv32_eth_axi rv32_native_soc rv32_ooo_core_bd rv32_mem_arbiter_bd rv32_axi_bridge_bd rv32_cache_bd} {
  add_files -norecurse [file join $root rtl $f.vhd]
}
set_property file_type {VHDL 2008} [get_files *.vhd]
set_property file_type VHDL [get_files *_bd.vhd]
set_property file_type VHDL [get_files {rv32_clint_axi.vhd rv32_plic_axi.vhd rv32_eth_axi.vhd}]
add_files -fileset constrs_1 -norecurse [file join $root constraints timing.xdc]
# MII clocks/IO timing and the reference Zynq-7010 Ethernet pins (bank 34).
add_files -fileset constrs_1 -norecurse [file join $root constraints ethernet.xdc]
add_files -fileset constrs_1 -norecurse [file join $root constraints console.xdc]
update_compile_order -fileset sources_1
create_bd_design riscv_soc
# RV32_STREAM=1 adds the FPGA framebuffer streamer (Ethernet block + S_AXI_HP1).
set stream [expr {[info exists ::env(RV32_STREAM)] && $::env(RV32_STREAM) eq "1"}]
create_bd_cell -type module -reference rv32_ooo_core_bd cpu
# Default: the Linux profile (M/S/U privilege, PMP, Sv32) booting the interrupt
# firmware. RV32_BARE_BOOT=1 selects the bare smoke profile and its EBREAK fixture.
set irq_boot 1
if {[info exists ::env(RV32_BARE_BOOT)] && $::env(RV32_BARE_BOOT) eq "1"} {set irq_boot 0}
# RV32_HW_BRINGUP=1: Zynq-7010 board variant. Adds S_AXI_GP0 so the RISC-V reaches
# the PS peripherals (PS UART1 on J7 at 0xE0001000, the OpenSBI console) and boots
# the Linux handoff stub (build/board/linux_boot.coe) instead of the IRQ firmware.
set hw_bringup [expr {[info exists ::env(RV32_HW_BRINGUP)] && $::env(RV32_HW_BRINGUP) eq "1"}]
if {$irq_boot} {
  set_property -dict [list CONFIG.PRIVILEGED_ENABLE {true} CONFIG.MMU_ENABLE {true} CONFIG.TLB_BITS {3}] [get_bd_cells cpu]
}
create_bd_cell -type module -reference rv32_cache_bd instruction_cache
create_bd_cell -type module -reference rv32_cache_bd data_cache
create_bd_cell -type module -reference rv32_mem_arbiter_bd memory_arbiter
create_bd_cell -type module -reference rv32_axi_bridge_bd axi_master
# 8 KiB caches with 32-byte lines; each line fill is one 8-beat AXI4 burst.
foreach cache {instruction_cache data_cache} {
  set_property -dict [list CONFIG.INDEX_BITS {8} CONFIG.LINE_BITS {3}] [get_bd_cells $cache]
}
set_property CONFIG.BURST_LEN {8} [get_bd_cells axi_master]
# Data-cache write combining over DDR: stores merge into a line buffer that is
# written back as one burst. FENCE.I and instruction fills wait until it is empty.
set_property CONFIG.WRITE_COMBINE {true} [get_bd_cells data_cache]
create_bd_cell -type module -reference rv32_clint_axi clint
create_bd_cell -type module -reference rv32_plic_axi plic
create_bd_cell -type module -reference rv32_eth_axi ethernet
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 zynq_ps
# Zynq-7010 PS preset from the MIT-licensed community project KeitetsuWorks/EBAZ4205
# (vivado/ebaz4205.tcl; copy in third_party/ebaz4205-keitetsu/bd.tcl): DDR3 16-bit at 533 MHz with
# MT41K128M16 timing for the fitted EM6GD16EWKG, PLLs, PS UART1/SD0/NAND on MIO
# for the ARM loader. The PS GEM is not enabled: the PL MAC owns the MII pins.
# FCLK3 (25 MHz) feeds the PHY reference pin U18 as in that project, for boards
# without crystal Y3. FCLK0/HP0 drive the RISC-V SoC.
set_property -dict [list CONFIG.PCW_USE_S_AXI_HP0 {1} CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {32} \
  CONFIG.PCW_USE_M_AXI_GP0 {0} CONFIG.PCW_EN_CLK0_PORT {1} CONFIG.PCW_EN_RST0_PORT {1} \
  CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {50} CONFIG.PCW_FPGA_FCLK0_ENABLE {1} \
  CONFIG.PCW_EN_CLK3_PORT {1} CONFIG.PCW_FPGA_FCLK3_ENABLE {1} CONFIG.PCW_FPGA3_PERIPHERAL_FREQMHZ {25} \
  CONFIG.PCW_FCLK_CLK3_BUF {TRUE} \
  CONFIG.PCW_CPU_CPU_PLL_FREQMHZ {1333.333} CONFIG.PCW_DDR_DDR_PLL_FREQMHZ {1066.667} \
  CONFIG.PCW_IO_IO_PLL_FREQMHZ {1400.000} CONFIG.PCW_DDR_RAM_HIGHADDR {0x0FFFFFFF} \
  CONFIG.PCW_UIPARAM_DDR_PARTNO {MT41K128M16 JT-125} CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH {16 Bit} \
  CONFIG.PCW_UIPARAM_DDR_BANK_ADDR_COUNT {3} CONFIG.PCW_UIPARAM_DDR_ROW_ADDR_COUNT {14} \
  CONFIG.PCW_UIPARAM_DDR_COL_ADDR_COUNT {10} CONFIG.PCW_UIPARAM_DDR_DEVICE_CAPACITY {2048 MBits} \
  CONFIG.PCW_UIPARAM_DDR_DRAM_WIDTH {16 Bits} CONFIG.PCW_UIPARAM_DDR_ECC {Disabled} \
  CONFIG.PCW_UIPARAM_DDR_SPEED_BIN {DDR3_1066F} CONFIG.PCW_UIPARAM_DDR_CL {7} CONFIG.PCW_UIPARAM_DDR_CWL {6} \
  CONFIG.PCW_UIPARAM_DDR_T_RCD {7} CONFIG.PCW_UIPARAM_DDR_T_RP {7} CONFIG.PCW_UIPARAM_DDR_T_RC {48.75} \
  CONFIG.PCW_UIPARAM_DDR_T_RAS_MIN {35.0} CONFIG.PCW_UIPARAM_DDR_T_FAW {40.0} \
  CONFIG.PCW_UART1_PERIPHERAL_ENABLE {1} CONFIG.PCW_UART1_UART1_IO {MIO 24 .. 25} \
  CONFIG.PCW_UART1_GRP_FULL_ENABLE {0} CONFIG.PCW_UART_PERIPHERAL_FREQMHZ {100} \
  CONFIG.PCW_SD0_PERIPHERAL_ENABLE {1} CONFIG.PCW_SD0_SD0_IO {MIO 40 .. 45} \
  CONFIG.PCW_SD0_GRP_CD_ENABLE {1} CONFIG.PCW_SD0_GRP_CD_IO {MIO 34} \
  CONFIG.PCW_SD0_GRP_WP_ENABLE {0} CONFIG.PCW_SD0_GRP_POW_ENABLE {0} CONFIG.PCW_SDIO_PERIPHERAL_FREQMHZ {25} \
  CONFIG.PCW_NAND_PERIPHERAL_ENABLE {1} CONFIG.PCW_NAND_NAND_IO {MIO 0 2.. 14} CONFIG.PCW_NAND_GRP_D8_ENABLE {0} \
  CONFIG.PCW_NAND_CYCLES_T_RR {20} CONFIG.PCW_NAND_CYCLES_T_AR {10} CONFIG.PCW_NAND_CYCLES_T_CLR {20} \
  CONFIG.PCW_NAND_CYCLES_T_WP {25} CONFIG.PCW_NAND_CYCLES_T_REA {20} CONFIG.PCW_NAND_CYCLES_T_WC {50} \
  CONFIG.PCW_NAND_CYCLES_T_RC {50} CONFIG.PCW_SMC_PERIPHERAL_FREQMHZ {100} \
  CONFIG.PCW_MIO_0_PULLUP {disabled} CONFIG.PCW_MIO_14_PULLUP {disabled} \
  CONFIG.PCW_QSPI_PERIPHERAL_ENABLE {0} CONFIG.PCW_GPIO_MIO_GPIO_ENABLE {1} CONFIG.PCW_GPIO_MIO_GPIO_IO {MIO} \
  CONFIG.PCW_ENET0_PERIPHERAL_ENABLE {0}] [get_bd_cells zynq_ps]
if {$hw_bringup} {
  # S_AXI_GP0: RISC-V access to PS UART1/SD0. S_AXI_HP1 (64-bit): the Ethernet
  # block's framebuffer streamer reads DDR there (rtl/rv32_fb_stream.vhd).
  set_property CONFIG.PCW_USE_S_AXI_GP0 {1} [get_bd_cells zynq_ps]
  # One EMIO GPIO (PS GPIO 54): the ARM board controller drives the green LED.
  set_property -dict [list CONFIG.PCW_GPIO_EMIO_GPIO_ENABLE {1} CONFIG.PCW_GPIO_EMIO_GPIO_IO {1}] [get_bd_cells zynq_ps]
  if {$stream} {
    set_property -dict [list CONFIG.PCW_USE_S_AXI_HP1 {1} CONFIG.PCW_S_AXI_HP1_DATA_WIDTH {64}] [get_bd_cells zynq_ps]
  }
}
make_bd_intf_pins_external [get_bd_intf_pins zynq_ps/DDR]
make_bd_intf_pins_external [get_bd_intf_pins zynq_ps/FIXED_IO]
# 25 MHz PHY reference clock (pin U18: constraints/ethernet.xdc).
make_bd_pins_external [get_bd_pins zynq_ps/FCLK_CLK3]
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 reset_controller
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_one
set_property CONFIG.CONST_VAL {1} [get_bd_cells const_one]
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_zero
set_property CONFIG.CONST_VAL {0} [get_bd_cells const_zero]
foreach width {4 6 32} {
  create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 const_zero_$width
  set_property -dict [list CONFIG.CONST_VAL {0} CONFIG.CONST_WIDTH $width] [get_bd_cells const_zero_$width]
}
connect_bd_net [get_bd_pins const_one/dout] [get_bd_pins reset_controller/dcm_locked] [get_bd_pins reset_controller/aux_reset_in]
connect_bd_net [get_bd_pins const_zero/dout] [get_bd_pins reset_controller/mb_debug_sys_rst]
connect_bd_net [get_bd_pins zynq_ps/FCLK_RESET0_N] [get_bd_pins reset_controller/ext_reset_in]
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_fabric
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI [expr {$hw_bringup ? 7 : 6}]] [get_bd_cells axi_fabric]
# One master: a shared-access (minimize area) crossbar is enough.
set_property CONFIG.STRATEGY {1} [get_bd_cells axi_fabric]
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_bram_ctrl:4.1 boot_memory_controller
set_property -dict [list CONFIG.DATA_WIDTH {32} CONFIG.SINGLE_PORT_BRAM {1} CONFIG.PROTOCOL {AXI4LITE}] [get_bd_cells boot_memory_controller]
create_bd_cell -type ip -vlnv xilinx.com:ip:blk_mem_gen:8.4 boot_memory
set_property -dict [list CONFIG.Memory_Type {Single_Port_RAM} CONFIG.Use_Byte_Write_Enable {true} \
  CONFIG.Byte_Size {8} CONFIG.Write_Width_A {32} CONFIG.Write_Depth_A {4096} \
  CONFIG.Use_BRAM_Block {Stand_Alone} CONFIG.Enable_32bit_Address {true} \
  CONFIG.Register_PortA_Output_of_Memory_Primitives {false}] [get_bd_cells boot_memory]
set boot_coe [file join $root software boot smoke.coe]
if {$irq_boot} {set boot_coe [file join $root build privilege interrupts_bd.coe]}
if {$hw_bringup} {set boot_coe [file join $root build board linux_boot.coe]}
set_property -dict [list CONFIG.Load_Init_File {true} CONFIG.Coe_File $boot_coe] [get_bd_cells boot_memory]
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_uart16550:2.0 console_uart
connect_bd_intf_net [get_bd_intf_pins axi_master/M_AXI] [get_bd_intf_pins axi_fabric/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_fabric/M00_AXI] [get_bd_intf_pins boot_memory_controller/S_AXI]
connect_bd_intf_net [get_bd_intf_pins boot_memory_controller/BRAM_PORTA] [get_bd_intf_pins boot_memory/BRAM_PORTA]
# Stand-alone BRAM mode preserves COE loading. Vivado reports a MASTER_TYPE
# metadata mismatch and pads the 14-bit controller address to the 32-bit byte
# address input; the generated-IP boot regression verifies this connection.
connect_bd_intf_net [get_bd_intf_pins axi_fabric/M01_AXI] [get_bd_intf_pins console_uart/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_fabric/M02_AXI] [get_bd_intf_pins zynq_ps/S_AXI_HP0]
foreach {cpu_pin cache_pin} {i_valid req_valid i_addr req_addr i_ready req_ready i_rdata req_rdata i_error req_error} {
  connect_bd_net [get_bd_pins cpu/$cpu_pin] [get_bd_pins instruction_cache/$cache_pin]
}
foreach {arb_pin cache_pin} {i_valid mem_valid i_addr mem_addr i_ready mem_ready i_rdata mem_rdata i_error mem_error} {
  connect_bd_net [get_bd_pins memory_arbiter/$arb_pin] [get_bd_pins instruction_cache/$cache_pin]
}
foreach {cpu_pin cache_pin} {d_valid req_valid d_write req_write d_addr req_addr d_wdata req_wdata d_wstrb req_wstrb d_ready req_ready d_rdata req_rdata d_error req_error} {
  connect_bd_net [get_bd_pins cpu/$cpu_pin] [get_bd_pins data_cache/$cache_pin]
}
foreach {arb_pin cache_pin} {d_valid mem_valid d_write mem_write d_addr mem_addr d_wdata mem_wdata d_wstrb mem_wstrb d_ready mem_ready d_rdata mem_rdata d_error mem_error} {
  connect_bd_net [get_bd_pins memory_arbiter/$arb_pin] [get_bd_pins data_cache/$cache_pin]
}
connect_bd_net [get_bd_pins const_zero/dout] [get_bd_pins instruction_cache/req_write] [get_bd_pins data_cache/invalidate]
connect_bd_net [get_bd_pins cpu/icache_invalidate] [get_bd_pins instruction_cache/invalidate]
# Next-address hints let each cache read its data RAM a cycle early.
connect_bd_net [get_bd_pins cpu/i_hint] [get_bd_pins instruction_cache/req_hint]
connect_bd_net [get_bd_pins cpu/d_hint] [get_bd_pins data_cache/req_hint]
connect_bd_net [get_bd_pins instruction_cache/miss_event] [get_bd_pins cpu/event_imiss]
connect_bd_net [get_bd_pins data_cache/miss_event] [get_bd_pins cpu/event_dmiss]
connect_bd_intf_net [get_bd_intf_pins axi_fabric/M03_AXI] [get_bd_intf_pins clint/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_fabric/M04_AXI] [get_bd_intf_pins plic/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_fabric/M05_AXI] [get_bd_intf_pins ethernet/S_AXI]
if {$hw_bringup} {
  connect_bd_intf_net [get_bd_intf_pins axi_fabric/M06_AXI] [get_bd_intf_pins zynq_ps/S_AXI_GP0]
  # AXI4 read master -> AXI3 HP1 slave through a 1x1 interconnect (protocol conversion).
  if {$stream} {
    set_property CONFIG.STREAM_ENABLE {true} [get_bd_cells ethernet]
    create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 stream_fabric
    set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] [get_bd_cells stream_fabric]
    connect_bd_intf_net [get_bd_intf_pins ethernet/M_AXI] [get_bd_intf_pins stream_fabric/S00_AXI]
    connect_bd_intf_net [get_bd_intf_pins stream_fabric/M00_AXI] [get_bd_intf_pins zynq_ps/S_AXI_HP1]
  }
}
connect_bd_net [get_bd_pins clint/irq_msip] [get_bd_pins cpu/irq_msip]
connect_bd_net [get_bd_pins clint/irq_mtip] [get_bd_pins cpu/irq_mtip]
connect_bd_net [get_bd_pins clint/time_value] [get_bd_pins cpu/time_value]
connect_bd_net [get_bd_pins plic/irq_meip] [get_bd_pins cpu/irq_meip]
connect_bd_net [get_bd_pins plic/irq_seip] [get_bd_pins cpu/irq_seip]
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 peripheral_irqs
# PLIC source 1: UART, source 2: Ethernet.
connect_bd_net [get_bd_pins console_uart/ip2intc_irpt] [get_bd_pins peripheral_irqs/In0]
if {$hw_bringup} {
  # Board variant: PLIC source 3 = PS UART1 (J7 console, Linux xuartps), source 4
  # = PS SD0 (reserved for an SD root filesystem); both reached over S_AXI_GP0.
  set_property -dict [list CONFIG.PCW_USE_FABRIC_INTERRUPT {1} CONFIG.PCW_P2F_UART1_INTR {1} \
    CONFIG.PCW_P2F_SDIO0_INTR {1}] [get_bd_cells zynq_ps]
  set_property -dict [list CONFIG.NUM_PORTS {5} CONFIG.IN0_WIDTH {1} CONFIG.IN1_WIDTH {1} CONFIG.IN2_WIDTH {1} \
    CONFIG.IN3_WIDTH {1} CONFIG.IN4_WIDTH {4}] [get_bd_cells peripheral_irqs]
  connect_bd_net [get_bd_pins ethernet/irq] [get_bd_pins peripheral_irqs/In1]
  connect_bd_net [get_bd_pins zynq_ps/IRQ_P2F_UART1] [get_bd_pins peripheral_irqs/In2]
  connect_bd_net [get_bd_pins zynq_ps/IRQ_P2F_SDIO0] [get_bd_pins peripheral_irqs/In3]
  connect_bd_net [get_bd_pins const_zero_4/dout] [get_bd_pins peripheral_irqs/In4]
} else {
  set_property -dict [list CONFIG.NUM_PORTS {3} CONFIG.IN0_WIDTH {1} CONFIG.IN1_WIDTH {1} CONFIG.IN2_WIDTH {6}] [get_bd_cells peripheral_irqs]
  connect_bd_net [get_bd_pins ethernet/irq] [get_bd_pins peripheral_irqs/In1]
  connect_bd_net [get_bd_pins const_zero_6/dout] [get_bd_pins peripheral_irqs/In2]
}
connect_bd_net [get_bd_pins peripheral_irqs/dout] [get_bd_pins plic/irq_sources]
connect_bd_net [get_bd_pins const_zero_4/dout] [get_bd_pins instruction_cache/req_wstrb]
connect_bd_net [get_bd_pins const_zero_32/dout] [get_bd_pins instruction_cache/req_wdata]
connect_bd_net [get_bd_pins instruction_cache/mem_burst] [get_bd_pins memory_arbiter/i_burst]
connect_bd_net [get_bd_pins data_cache/mem_burst] [get_bd_pins memory_arbiter/d_burst]
connect_bd_net [get_bd_pins data_cache/wc_empty] [get_bd_pins cpu/dstore_empty] [get_bd_pins memory_arbiter/fetch_allowed]
connect_bd_net [get_bd_pins instruction_cache/mem_valid] [get_bd_pins data_cache/flush_request]
foreach sig {req_valid req_write req_addr req_wdata req_wstrb req_ready req_rdata req_error req_burst req_last} {
  connect_bd_net [get_bd_pins memory_arbiter/$sig] [get_bd_pins axi_master/$sig]
}
set clocks {cpu/clk instruction_cache/clk data_cache/clk memory_arbiter/clk axi_master/clk reset_controller/slowest_sync_clk \
  axi_fabric/ACLK axi_fabric/S00_ACLK axi_fabric/M00_ACLK axi_fabric/M01_ACLK axi_fabric/M02_ACLK axi_fabric/M03_ACLK axi_fabric/M04_ACLK axi_fabric/M05_ACLK clint/clk plic/clk ethernet/clk \
  zynq_ps/S_AXI_HP0_ACLK boot_memory_controller/s_axi_aclk console_uart/s_axi_aclk}
set resets {cpu/resetn instruction_cache/resetn data_cache/resetn memory_arbiter/resetn axi_master/resetn axi_fabric/ARESETN \
  axi_fabric/S00_ARESETN axi_fabric/M00_ARESETN axi_fabric/M01_ARESETN axi_fabric/M02_ARESETN axi_fabric/M03_ARESETN axi_fabric/M04_ARESETN axi_fabric/M05_ARESETN clint/resetn plic/resetn ethernet/resetn \
  boot_memory_controller/s_axi_aresetn console_uart/s_axi_aresetn}
if {$hw_bringup} {
  lappend clocks axi_fabric/M06_ACLK zynq_ps/S_AXI_GP0_ACLK
  lappend resets axi_fabric/M06_ARESETN
  if {$stream} {
    lappend clocks zynq_ps/S_AXI_HP1_ACLK stream_fabric/ACLK stream_fabric/S00_ACLK stream_fabric/M00_ACLK
    lappend resets stream_fabric/ARESETN stream_fabric/S00_ARESETN stream_fabric/M00_ARESETN
  }
}
foreach pin $clocks {connect_bd_net [get_bd_pins zynq_ps/FCLK_CLK0] [get_bd_pins $pin]}
foreach pin $resets {
  connect_bd_net [get_bd_pins reset_controller/peripheral_aresetn] [get_bd_pins $pin]
}
# PL UART on the DATA1 header (pins: constraints/console.xdc).
make_bd_pins_external [get_bd_pins console_uart/sin]
make_bd_pins_external [get_bd_pins console_uart/sout]
foreach pin {ctsn dcdn dsrn rin} {
  connect_bd_net [get_bd_pins const_one/dout] [get_bd_pins console_uart/$pin]
}
# MII to the onboard IP101GA PHY (pins: constraints/ethernet.xdc).
foreach pin {mii_rx_clk mii_rx_dv mii_rxd mii_tx_clk mii_tx_en mii_txd} {
  make_bd_pins_external [get_bd_pins ethernet/$pin]
}
make_bd_pins_external [get_bd_pins cpu/halted]
if {$hw_bringup} {
  # Board monitor pins (constraints/monitor.xdc): the RISC-V clock forwarded to
  # DATA1 pin 7 for a scope or frequency counter, and the green LED, which the
  # ARM board controller blinks on each RISC-V Linux heartbeat.
  create_bd_port -dir O -type clk clk_mon
  set_property CONFIG.FREQ_HZ 50000000 [get_bd_ports clk_mon]
  connect_bd_net [get_bd_pins zynq_ps/FCLK_CLK0] [get_bd_ports clk_mon]
  create_bd_port -dir O -from 0 -to 0 led_green
  connect_bd_net [get_bd_pins zynq_ps/GPIO_O] [get_bd_ports led_green]
  add_files -fileset constrs_1 -norecurse [file join $root constraints monitor.xdc]
}
# fault_pc/fault_cause stay internal (simulation reads them): 64 debug pins
# do not fit beside the Ethernet bank and have no board connection.
assign_bd_address -offset 0x00010000 -range 0x00004000 -target_address_space [get_bd_addr_spaces axi_master/M_AXI] [get_bd_addr_segs boot_memory_controller/S_AXI/Mem0] -force
assign_bd_address -offset 0x10000000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_master/M_AXI] [get_bd_addr_segs console_uart/S_AXI/Reg] -force
assign_bd_address -offset 0x08000000 -range 0x08000000 -target_address_space [get_bd_addr_spaces axi_master/M_AXI] [get_bd_addr_segs zynq_ps/S_AXI_HP0/HP0_DDR_LOWOCM] -force
assign_bd_address -offset 0x02000000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_master/M_AXI] [get_bd_addr_segs clint/s_axi/reg0] -force
assign_bd_address -offset 0x40000000 -range 0x04000000 -target_address_space [get_bd_addr_spaces axi_master/M_AXI] [get_bd_addr_segs plic/s_axi/reg0] -force
assign_bd_address -offset 0x10020000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_master/M_AXI] [get_bd_addr_segs ethernet/s_axi/reg0] -force
if {$hw_bringup} {
  assign_bd_address -offset 0xE0000000 -range 0x00400000 -target_address_space [get_bd_addr_spaces axi_master/M_AXI] [get_bd_addr_segs zynq_ps/S_AXI_GP0/GP0_IOP] -force
  if {$stream} {
    assign_bd_address -offset 0x00000000 -range 0x10000000 -target_address_space [get_bd_addr_spaces ethernet/M_AXI] [get_bd_addr_segs zynq_ps/S_AXI_HP1/HP1_DDR_LOWOCM] -force
  }
}
validate_bd_design
save_bd_design
generate_target all [get_files riscv_soc.bd]
set wrapper [make_wrapper -files [get_files riscv_soc.bd] -top]
add_files -norecurse $wrapper
set_property top riscv_soc_wrapper [current_fileset]
foreach f [glob -nocomplain [file join $root sim *.vhd]] {
  add_files -fileset sim_1 -norecurse $f
  set_property file_type {VHDL 2008} [get_files $f]
}
foreach name {program.hex data.hex expected.txt stores.txt} {
  set path [file join $root sim fixtures $name]
  add_files -fileset sim_1 -norecurse $path
  set_property file_type {Data Files} [get_files $path]
}
set_property top tb_core [get_filesets sim_1]
update_compile_order -fileset sources_1
write_bd_tcl -force [file join $root reports riscv_soc_export.tcl]
report_ip_status -file [file join $root reports ip_status.rpt]
puts "RV32_PROJECT_CREATED [file join $out rv32_zynq.xpr]"
close_project
