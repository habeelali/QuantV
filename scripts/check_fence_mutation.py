"""Prove the self-modification regression detects a disconnected I$ invalidate.
Compile an isolated testbench mutant; never edit the production RTL/testbench.
"""
import json,os,pathlib,shutil,subprocess
ROOT=pathlib.Path(__file__).resolve().parents[1]
WORK=ROOT/'build'/'fence_mutant'
def main():
    WORK.mkdir(parents=True,exist_ok=True)
    executable=os.environ.get('GHDL',shutil.which('ghdl') or 'ghdl')
    original=(ROOT/'sim'/'tb_core.vhd').read_text()
    old="port map(clk,resetn,ici,iv"
    assert original.count(old)==1
    (WORK/'tb_core_mutant.vhd').write_text(original.replace(old,"port map(clk,resetn,'0',iv"))
    sources=[ROOT/'rtl'/f'{n}.vhd' for n in ['rv32_pkg','rv32_alu','rv32_predictor','rv32_cache','rv32_muldiv','rv32_atomic','rv32_csr','rv32_pmp','rv32_mmu','rv32_mem_mux2','rv32_ooo_core','rv32_mem_arbiter','rv32_axi_bridge','rv32_axi_bridge_bd','rv32_mem_arbiter_bd']]+[WORK/'tb_core_mutant.vhd']
    p=subprocess.run([executable,'-a','--std=08']+list(map(str,sources)),cwd=WORK,capture_output=True,text=True)
    if p.returncode:raise RuntimeError(p.stdout+p.stderr)
    for f in ['program.hex','data.hex','expected.txt','stores.txt']:
        shutil.copy2(ROOT/'build'/'vectors'/'self_modify'/f,WORK/f)
    p=subprocess.run([executable,'-r','--std=08','tb_core','-gBUS_AXI=true','-gUSE_CACHE=true','--assert-level=error'],cwd=WORK,capture_output=True,text=True,timeout=60)
    output=p.stdout+p.stderr;(ROOT/'reports'/'fence_mutation.log').write_text(output,encoding='utf-8')
    mismatch=next((l for l in output.splitlines() if 'result mismatch' in l or 'retirement identity mismatch' in l),None)
    if not(p.returncode and mismatch):raise RuntimeError('Mutation escaped test!\n'+output)
    result=dict(status='PASS',mutant_detected=True,mutation='disconnect instruction-cache invalidate',evidence=mismatch)
    (ROOT/'reports'/'fence_mutation.json').write_text(json.dumps(result,indent=2));print('FENCE_MUTATION_PASS',result['evidence'])
if __name__=='__main__':main()
