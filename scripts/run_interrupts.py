"""Cross-check peripheral registers and real CPU interrupt firmware in GHDL/XSim."""
import json,os,pathlib,shutil,subprocess
from import_upstream import words
ROOT=pathlib.Path(__file__).resolve().parents[1]
WORK=ROOT/'build'/'sim_interrupts'
BIN=pathlib.Path(os.environ.get('VIVADO_BIN',r'C:\Xilinx\Vivado\2024.2\bin'))
def execute(command,log):
    p=subprocess.run(list(map(str,command)),cwd=WORK,capture_output=True,text=True,timeout=180)
    out=p.stdout+p.stderr;(ROOT/'reports'/log).write_text(out)
    if p.returncode or any(s in out for s in ['ERROR:','Failure:','Fatal:']):raise RuntimeError(out[-3500:])
    return out
def main():
    summary=ROOT/'reports'/'interrupts.json';summary.unlink(missing_ok=True)
    WORK.mkdir(parents=True,exist_ok=True)
    blob=(ROOT/'build/privilege/interrupts.text.bin').read_bytes()
    (WORK/'program.hex').write_text(''.join(f'{v:08x}\n' for v in words(blob)))
    names=['rv32_pkg','rv32_alu','rv32_predictor','rv32_cache','rv32_muldiv','rv32_atomic','rv32_csr','rv32_pmp','rv32_mmu','rv32_mem_mux2','rv32_ooo_core','rv32_mem_arbiter','rv32_axi_bridge','rv32_axi_regs','rv32_clint','rv32_plic','rv32_clint_axi','rv32_plic_axi']
    sources=[ROOT/'rtl'/f'{n}.vhd' for n in names]+[ROOT/'sim/tb_interrupts.vhd',ROOT/'sim/tb_soc_interrupts.vhd']
    ghdl=os.environ.get('GHDL',shutil.which('ghdl') or 'ghdl')
    execute([ghdl,'-a','--std=08']+sources,'interrupts_ghdl_compile.log')
    results={}
    for sim in ['ghdl','xsim']:
        if sim=='xsim':execute([BIN/'xvhdl.bat','--2008']+sources,'interrupts_xsim_compile.log')
        for bench in ['tb_interrupts','tb_soc_interrupts','tb_soc_interrupts_uncached']:
            if sim=='ghdl':
                args=['-r','--std=08',bench if not bench.endswith('_uncached') else 'tb_soc_interrupts']
                if bench.endswith('_uncached'):args+=['-gUSE_CACHE=false']
                out=execute([ghdl]+args+['--assert-level=error'],f'{sim}_{bench}.log')
            else:
                execute([BIN/'xelab.bat',bench,'-s',bench,'-debug','typical'],f'{sim}_{bench}_elaborate.log')
                out=execute([BIN/'xsim.bat',bench,'-runall'],f'{sim}_{bench}.log')
            marker=next((l for l in out.splitlines() if 'INTERRUPTS_PASS' in l),None)
            if not marker:raise RuntimeError(out)
            results[sim+'/'+bench]=dict(status='PASS',result=marker);print(sim,marker,flush=True)
    summary.write_text(json.dumps(results,indent=2))
if __name__=='__main__':main()
