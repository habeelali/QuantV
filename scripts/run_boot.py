"""Attempt unmodified OpenSBI on the actual VHDL CPU with modeled RAM/UART."""
import hashlib,json,os,pathlib,shutil,subprocess,time
from import_upstream import words
ROOT=pathlib.Path(__file__).resolve().parents[1];WORK=ROOT/'build/sim_boot'
def main():
    summary=ROOT/'reports/boot.json';summary.unlink(missing_ok=True);WORK.mkdir(parents=True,exist_ok=True)
    paths={'firmware':ROOT/'build/opensbi/platform/generic/firmware/fw_jump.bin',
           'boot':ROOT/'build/boot/reset.bin','payload':ROOT/'build/boot/payload.bin','dtb':ROOT/'build/software/rv32-zynq.dtb'}
    hashes={}
    for name,path in paths.items():
        data=path.read_bytes();hashes[name]=hashlib.sha256(data).hexdigest()
        (WORK/(name+'.hex')).write_text(''.join(f'{v:08x}\n' for v in words(data)))
    names=['rv32_pkg','rv32_alu','rv32_predictor','rv32_cache','rv32_muldiv','rv32_atomic','rv32_csr','rv32_pmp','rv32_mmu','rv32_mem_mux2','rv32_ooo_core','rv32_mem_arbiter','rv32_axi_bridge','rv32_axi_regs','rv32_clint','rv32_plic','rv32_clint_axi','rv32_plic_axi']
    ghdl=os.environ.get('GHDL',shutil.which('ghdl') or 'ghdl')
    p=subprocess.run([ghdl,'-a','--std=08']+[str(ROOT/'rtl'/f'{n}.vhd') for n in names]+[str(ROOT/'sim/tb_boot.vhd')],cwd=WORK,capture_output=True,text=True)
    (ROOT/'reports/boot_compile.log').write_text(p.stdout+p.stderr)
    if p.returncode:raise RuntimeError(p.stdout+p.stderr)
    start=time.monotonic()
    with (ROOT/'reports/boot.log').open('w') as log:
        try:
            p=subprocess.run([ghdl,'-r','--std=08','tb_boot','--assert-level=error','--max-stack-alloc=0'],cwd=WORK,stdout=log,stderr=subprocess.STDOUT,timeout=600)
            output=(ROOT/'reports/boot.log').read_text();passed=p.returncode==0 and 'BOOT_PASS' in output
        except subprocess.TimeoutExpired:
            output=(ROOT/'reports/boot.log').read_text();passed=False
    console=(WORK/'console.log').read_text() if (WORK/'console.log').exists() else ''
    (ROOT/'reports/boot_console.log').write_text(console)
    result=dict(status='PASS' if passed else 'FAIL',seconds=round(time.monotonic()-start,2),image_sha256=hashes,
       result=next((l for l in output.splitlines() if 'BOOT_PASS' in l),output[-1500:]),
       limits=['Behavioral RAM/UART, not PS DDR or wire-level UART','No Linux kernel or userspace in this test'])
    summary.write_text(json.dumps(result,indent=2));print(json.dumps(result,indent=2))
    if not passed:raise SystemExit(1)
if __name__=='__main__':main()
