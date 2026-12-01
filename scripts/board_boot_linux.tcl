# XSDB: boot Linux on the RISC-V in the Zynq-7010 PL over JTAG (volatile only:
# nothing is written to flash). Run from the repository root:
#   xsdb scripts/board_boot_linux.tcl
# Inputs: build/board/riscv_soc_wrapper.bit + riscv_soc.xsa (RV32_HW_BRINGUP
# build), build/board/ddr_clear.elf, build/board/ps7_init.tcl and
# build/board/load/segments.tcl
# (scripts/prepare_board_images.py), and build/board/armctl.elf when present
# (scripts/build_board_apps.sh). RV32_XVC_URL selects the cable.
set url "TCP:127.0.0.1:2543"
if {[info exists ::env(RV32_XVC_URL)]} {set url $::env(RV32_XVC_URL)}
set board build/board
proc now {} {return [clock milliseconds]}
proc elapsed {t} {return [format "%.1f s" [expr {([clock milliseconds] - $t) / 1000.0}]]}

connect -xvc-url $url
for {set i 0} {$i < 30} {incr i} { if {![catch {targets -set -nocase -filter {name =~ "APU*"}}]} break; after 1000 }
rst -system
after 2000
targets -set -nocase -filter {name =~ "*#0"}
catch {stop}

# PS: clocks, DDR, MIO (incl. PS UART1 on J7 at 115200) from the board .xsa.
source [file join $board ps7_init.tcl]
ps7_init
puts "PS7_INIT_DONE"

# Hold every PL reset (FCLK_RESET0 resets the RISC-V SoC) while loading.
mwr 0xF8000008 0xDF0D
mwr 0xF8000240 0xF

targets -set -nocase -filter {name =~ "xc7z010*"}
set t [now]
fpga -file [file join $board riscv_soc_wrapper.bit]
puts "FPGA_PROGRAMMED [elapsed $t]"
targets -set -nocase -filter {name =~ "*#0"}
# ps7_post_config minus its PL reset release (done once the images are in DDR):
# PS-PL level shifters, and the AFI 32-bit mode of S_AXI_HP0. Without the AFI
# bits HP0 stays 64-bit and the SoC's 32-bit writes land on the wrong lanes.
configparams force-mem-accesses 1
mwr 0xF8000008 0xDF0D
mask_write 0xF8000900 0x0000000F 0x0000000F
mask_write 0xF8008000 0x00000001 0x00000001
mask_write 0xF8008014 0x00000001 0x00000001
configparams force-mem-accesses 0
puts [format "PL_DONE INT_STS=%08x FPGA_RST_CTRL=%08x" [mrd -value 0xF800700C] [mrd -value 0xF8000240]]

# Zero the RISC-V DDR window with the ARM, then write only non-zero pages.
set t [now]
dow [file join $board ddr_clear.elf]
con
for {set i 0} {$i < 120} {incr i} { after 500; if {[catch {mrd -value 0x00300000} v] == 0 && $v == 0xD0E0C1E4} break }
stop
puts "DDR_CLEARED [elapsed $t] mailbox=[format %08x [mrd -value 0x00300000]]"

source [file join $board load segments.tcl]
set t [now]
set bytes 0
foreach seg $segments {
  lassign $seg addr file size
  dow -data $file $addr
  incr bytes $size
}
set secs [expr {([clock milliseconds] - $t) / 1000.0}]
puts [format "IMAGES_LOADED %d bytes in %.1f s (%.0f KB/s)" $bytes $secs [expr {$bytes / 1024.0 / $secs}]]

# Spot-check the first and last word of every segment.
set bad 0
foreach seg $segments {
  lassign $seg addr file size
  set f [open $file rb]; set data [read $f]; close $f
  foreach off [list 0 [expr {($size - 4) & ~3}]] {
    binary scan [string range $data $off [expr {$off + 3}]] iu want
    set got [mrd -value [expr {$addr + $off}]]
    if {$got != $want} { incr bad; puts [format "VERIFY_MISMATCH %08x got %08x want %08x" [expr {$addr + $off}] $got $want] }
  }
}
puts "VERIFY_DONE mismatches=$bad"
if {$bad} {puts "NOT_RELEASING_RESET"; exit 1}

# With the board controller (software/board/armctl.c, build/board/armctl.elf),
# ARM core 0 keeps running: it copies the DDR window for later reboots, then
# releases the PL reset itself. Without it, release the reset here and leave
# the ARM halted.
set armctl [file join $board armctl.elf]
if {[file exists $armctl] && ![info exists ::env(RV32_NO_ARMCTL)]} {
  mwr 0x00F00000 0                       ;# SNAP_INFO: copy the new images
  dow $armctl
  con
  set state 0
  targets -set -nocase -filter {name =~ "APU*"}
  for {set i 0} {$i < 60} {incr i} {
    after 500
    if {[catch {mrd -value 0x0F100008} state] == 0 && $state == 2} break
  }
  puts "ARMCTL_RUNNING state=$state (ARM board controller released the RISC-V; console on J7)"
} else {
  # Release the PL reset: the RISC-V runs the BRAM stub -> OpenSBI -> Linux.
  mwr 0xF8000240 0x0
  puts "RISCV_RELEASED (ARM core 0 stays halted; console on J7)"
}
