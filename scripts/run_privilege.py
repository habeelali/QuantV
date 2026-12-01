import argparse,json,os,pathlib,shutil,subprocess
from import_upstream import words
ROOT=pathlib.Path(__file__).resolve().parents[1]
WORK=ROOT/'build'/'sim_privilege'
BIN=pathlib.Path(os.environ.get('VIVADO_BIN',r'C:\Xilinx\Vivado\2024.2\bin'))
def execute(command,log):
    p=subprocess.run(list(map(str,command)),cwd=WORK,capture_output=True,text=True,timeout=180)
    out=p.stdout+p.stderr;(ROOT/'reports'/log).write_text(out,encoding='utf-8')
    if p.returncode or any(s in out for s in ['ERROR:','Failure:','Fatal:']):raise RuntimeError(out[-3000:])
    return out
def main():
    parser=argparse.ArgumentParser();parser.add_argument('--case',choices=['privilege','pmp','atomic_trap','sv32'],default='privilege');parser.add_argument('--mmu',action='store_true');parser.add_argument('--no-xsim',action='store_true',help='GHDL configurations only');args=parser.parse_args()
    summary=ROOT/'reports'/f'{args.case}{"_mmu" if args.mmu else ""}.json'
    summary.unlink(missing_ok=True)  # A failed rerun must not leave an old PASS summary.
    WORK.mkdir(parents=True,exist_ok=True)
    for section,name in [('text','program.hex'),('data','data.hex')]:
        blob=(ROOT/'build'/'privilege'/f'{args.case}.{section}.bin').read_bytes()
        (WORK/name).write_text(''.join(f'{v:08x}\n' for v in words(blob)))
    (WORK/'expected.txt').write_text('');(WORK/'stores.txt').write_text('')
    sources=[ROOT/'rtl'/f'{n}.vhd' for n in ['rv32_pkg','rv32_alu','rv32_predictor','rv32_cache','rv32_muldiv','rv32_atomic','rv32_csr','rv32_pmp','rv32_mmu','rv32_mem_mux2','rv32_ooo_core','rv32_mem_arbiter','rv32_axi_bridge','rv32_mem_arbiter_bd','rv32_axi_bridge_bd']]+[ROOT/'sim'/'tb_core.vhd',ROOT/'sim'/'tb_privilege.vhd']
    ghdl=os.environ.get('GHDL',shutil.which('ghdl') or 'ghdl')
    execute([ghdl,'-a','--std=08']+sources,'privilege_ghdl_compile.log');results={}
    for axi in [False,True]:
        for cache in [False,True]:
            name=f'ghdl_axi{int(axi)}_cache{int(cache)}'+('_mmu' if args.mmu else '')
            out=execute([ghdl,'-r','--std=08','tb_core','-gPRIVILEGE=true','-gSELF_CHECK=true',
              '-gBUS_AXI='+str(axi).lower(),'-gUSE_CACHE='+str(cache).lower(),'-gVIRTUAL_MEMORY='+str(args.mmu).lower(),'--assert-level=error'],name+'_'+args.case+'.log')
            marker=next((l for l in out.splitlines() if 'PRIVILEGE_PASS' in l),None)
            if not marker:raise RuntimeError(out)
            print(name,marker,flush=True);results[name]=dict(status='PASS',result=marker)
    if args.no_xsim:
        summary.write_text(json.dumps(results,indent=2));return
    execute([BIN/'xvhdl.bat','--2008']+sources,'privilege_xsim_compile.log')
    execute([BIN/'xelab.bat','tb_privilege_mmu' if args.mmu else 'tb_privilege','-s','privilege_test','-debug','typical'],'privilege_xsim_elaborate.log')
    out=execute([BIN/'xsim.bat','privilege_test','-runall'],args.case+('_mmu' if args.mmu else '')+'_xsim.log')
    marker=next((l for l in out.splitlines() if 'PRIVILEGE_PASS' in l),None)
    if not marker:raise RuntimeError(out)
    print('xsim_axi_cache',marker);results['xsim_axi_cache']=dict(status='PASS',result=marker)
    summary.write_text(json.dumps(results,indent=2))
if __name__=='__main__':main()
