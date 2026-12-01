# Board monitor pins (RV32_HW_BRINGUP build). Pin numbers are from the board
# vendor's reference XDC.
# clk_mon: FCLK0, the RISC-V core clock, on DATA1 header pin 7. Measure it with
# a scope or frequency counter against GND (DATA1 pin 10 or 12).
set_property -dict {PACKAGE_PIN B19 IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8} [get_ports clk_mon]
# led_green: PS GPIO 54 (EMIO), driven by the ARM board controller.
set_property -dict {PACKAGE_PIN W13 IOSTANDARD LVCMOS33} [get_ports {led_green[0]}]
# Neither output is timed against anything.
set_false_path -to [get_ports {clk_mon led_green[0]}]
