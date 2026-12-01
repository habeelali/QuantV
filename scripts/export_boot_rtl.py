"""Generate simulation Verilog from original VHDL; VHDL remains authoritative."""
import os,pathlib,shutil,subprocess
# RV32_BOOT_TOP=axi exports rv32_axi_soc (the BD's arbiter/AXI bridge/AXI CLINT+PLIC).
AXI=os.environ.get('RV32_BOOT_TOP','native')=='axi'
ROOT=pathlib.Path(__file__).resolve().parents[1];WORK=ROOT/('build/fast_boot_axi' if AXI else 'build/fast_boot')
TOP='rv32_axi_soc' if AXI else 'rv32_native_soc';TAG='axi_' if AXI else ''
WORK.mkdir(parents=True,exist_ok=True)
ghdl=os.environ.get('GHDL',shutil.which('ghdl') or 'ghdl')
names=['rv32_pkg','rv32_alu','rv32_predictor','rv32_cache','rv32_muldiv','rv32_atomic','rv32_csr','rv32_pmp','rv32_mmu','rv32_mem_mux2','rv32_ooo_core','rv32_clint','rv32_plic']
names+=['rv32_mem_arbiter','rv32_axi_bridge','rv32_axi_regs','rv32_clint_axi','rv32_plic_axi',
        'rv32_axi_native','rv32_eth_mac','rv32_fb_stream','rv32_eth_axi',TOP] if AXI else ['rv32_eth_mac',TOP]
p=subprocess.run([ghdl,'-a','--std=08']+[str(ROOT/'rtl'/f'{n}.vhd') for n in names],cwd=WORK,capture_output=True)
(ROOT/f'reports/{TAG}fast_boot_analyze.log').write_bytes(p.stdout+p.stderr)
if p.returncode:raise RuntimeError(p.stderr.decode())
with (WORK/'soc_generated.v').open('wb') as output:
    p=subprocess.run([ghdl,'--synth','--std=08','--out=verilog',TOP],cwd=WORK,stdout=output,stderr=subprocess.PIPE)
(ROOT/f'reports/{TAG}fast_boot_export.log').write_bytes(p.stderr)
if p.returncode:raise RuntimeError(p.stderr.decode())
for source,dest in [('build/boot/reset.bin','reset.bin'),('build/boot/payload.bin','payload.bin'),('build/opensbi/platform/generic/firmware/fw_jump.bin','fw_jump.bin'),('build/software/rv32-zynq.dtb','rv32-zynq.dtb')]:
    shutil.copyfile(ROOT/source,WORK/dest)
print('VHDL_EXPORTED_FOR_FAST_SIMULATION')
