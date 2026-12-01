# PL console UART and CPU halted indicator, from the Zynq-7010 board reference
# XDC (the board vendor reference XDC): DATA1 header pins 5/6
# and the red LED. Reference-board data; confirm on the delivered board before
# programming. Wire a 3.3 V USB-UART: adapter RX <- DATA1-5, adapter TX -> DATA1-6.
set_property -dict {PACKAGE_PIN A20 IOSTANDARD LVCMOS33} [get_ports sout_0]
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports sin_0]
set_property -dict {PACKAGE_PIN W14 IOSTANDARD LVCMOS33} [get_ports halted_0]
# 115200-baud UART and a status LED: asynchronous to every fabric clock.
set_false_path -from [get_ports sin_0]
set_false_path -to [get_ports {sout_0 halted_0}]
