# Third-party material

`ebaz4205-keitetsu/` holds the Zynq PS7 configuration from the KeitetsuWorks
EBAZ4205 project (https://github.com/KeitetsuWorks/EBAZ4205), under the MIT
license in that folder. `scripts/create_project.tcl` applies the same PS7
settings, and `scripts/compare_ps7_init.py` compares the generated
`ps7_init.tcl` against the copy here.

`scripts/build_upstream.sh` downloads riscv-tests
(https://github.com/riscv-software-src/riscv-tests) at commit
`3df703cd52d5f0d8224e3c50bf03c6cb70efff98` into `third_party/riscv-tests`,
which is not committed. Only the RV32 test bodies and the test macros are
used; the environment and linker script in `verification/upstream` are part
of this repository.

The Linux kernel, OpenSBI, BusyBox, musl and the Buildroot packages are
downloaded by the build scripts. `software/licenses/` has their license texts.

Vivado generates the AMD IP in the block design (PS7, AXI interconnect, BRAM
controller, UART16550, reset and constants). Those generated files are not in
this repository and fall under the Vivado license.
