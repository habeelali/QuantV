# Verify the saved project's default RTL simulation setup, including fixtures.
set root [file normalize [file join [file dirname [info script]] ..]]
open_project [file join $root vivado rv32_zynq.xpr]
set_property top tb_core [get_filesets sim_1]
set_property xsim.simulate.runtime 0ns [get_filesets sim_1]
launch_simulation -mode behavioral
run all
close_sim
close_project
