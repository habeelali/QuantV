"""Run actual Vivado XSim regressions; failures/nonzero/absent pass markers fail.
No hardware tools are invoked. Requires Vivado 2024.2 and Python 3.
"""
import argparse,json,os,pathlib,shutil,subprocess,time
from gen_tests import main as gen
ROOT=pathlib.Path(__file__).resolve().parents[1]
BIN=pathlib.Path(os.environ.get('VIVADO_BIN',r'C:\Xilinx\Vivado\2024.2\bin'))
WORK=ROOT/'build'/'xsim'
def run(tool,args,log):
    started=time.time()
    p=subprocess.run([str(BIN/(tool+'.bat'))]+list(map(str,args)),cwd=WORK,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=180)
    (ROOT/'reports'/log).write_text(p.stdout,encoding='utf-8')
    if p.returncode or any(x in p.stdout for x in ['severity failure','Failure:','Fatal:','Error:','ERROR:']):
        raise RuntimeError(f'{tool} failed: see reports/{log}\n'+p.stdout[-3000:])
    return p.stdout,time.time()-started
def main():
    global WORK
    ap=argparse.ArgumentParser();ap.add_argument('--mode',choices=['all','native','axi'],default='all');ap.add_argument('--case');ap.add_argument('--sim',choices=['xsim','ghdl'],default='xsim');ap.add_argument('--suite',choices=['all','custom','upstream'],default='custom');ap.add_argument('--no-predict',action='store_true');ap.add_argument('--cache',action='store_true');args=ap.parse_args()
    suffix=('_nopred' if args.no_predict else '')+('_cache' if args.cache else '')+('_'+args.case if args.case else '')
    summary=ROOT/'reports'/f'regression_{args.sim}_{args.mode}_{args.suite}{suffix}.json'
    summary.unlink(missing_ok=True)
    WORK=ROOT/'build'/('sim_'+args.sim+('_cache' if args.cache else '')+('_nopred' if args.no_predict else ''))
    WORK.mkdir(parents=True,exist_ok=True);gen();results={}
    manifest=json.loads((ROOT/'reports'/'vector_manifest.json').read_text())
    names=list(manifest['cases'])
    upstream=ROOT/'reports'/'upstream_vectors.json'
    if upstream.exists():names += ['upstream_'+name for name in json.loads(upstream.read_text())]
    sources=[ROOT/'rtl'/f'{n}.vhd' for n in ['rv32_pkg','rv32_alu','rv32_predictor','rv32_cache','rv32_muldiv','rv32_atomic','rv32_csr','rv32_pmp','rv32_mmu','rv32_mem_mux2','rv32_ooo_core','rv32_mem_arbiter','rv32_axi_bridge','rv32_mem_arbiter_bd','rv32_axi_bridge_bd']]+[ROOT/'sim'/'tb_core.vhd',ROOT/'sim'/'tb_axi.vhd',ROOT/'sim'/'tb_cached.vhd']
    def ghdl(args,log):
        executable=os.environ.get('GHDL',shutil.which('ghdl') or 'ghdl')
        start=time.time();p=subprocess.run([executable]+list(map(str,args)),cwd=WORK,capture_output=True,text=True,timeout=90)
        output=p.stdout+p.stderr;(ROOT/'reports'/log).write_text(output,encoding='utf-8')
        if p.returncode:raise RuntimeError(output)
        return output,time.time()-start
    for name in ['program.hex','data.hex','expected.txt','stores.txt']:shutil.copy2(ROOT/'build'/'vectors'/'directed'/name,WORK/name)
    if args.sim=='xsim':
        if args.no_predict:raise RuntimeError('--no-predict uses the GHDL generic path')
        run('xvhdl',['--2008']+sources,'xvhdl.log')
        # File I/O happens at simulation startup, so one snapshot serves all images.
        run('xelab',['tb_cached' if args.cache else 'tb_core','-s','core_test','-debug','typical'],'xelab.log')
        run('xelab',['tb_axi_cached' if args.cache else 'tb_axi','-s','axi_test','-debug','typical'],'xelab_axi.log')
    else:ghdl(['-a','--std=08']+sources,'ghdl_analyze.log')
    for mode,snapshot in [('native','core_test'),('axi','axi_test')]:
        if args.mode not in ['all',mode]:continue
        for case in [ROOT/'build'/'vectors'/name for name in sorted(names)]:
            if args.case and args.case!=case.name:continue
            if args.suite=='custom' and case.name.startswith('upstream_'):continue
            if args.suite=='upstream' and not case.name.startswith('upstream_'):continue
            for name in ['program.hex','data.hex','expected.txt','stores.txt']:shutil.copy2(case/name,WORK/name)
            suffix=('_nopred' if args.no_predict else '')+('_cache' if args.cache else '')
            log=f'test_{args.sim}_{mode}_{case.name}{suffix}.log'
            if args.sim=='xsim':output,seconds=run('xsim',[snapshot,'-runall'],log)
            else:output,seconds=ghdl(['-r','--std=08','tb_core','-gBUS_AXI='+str(mode=='axi').lower(),'-gPREDICTION='+str(not args.no_predict).lower(),'-gUSE_CACHE='+str(args.cache).lower(),'--assert-level=error'],log)
            if 'CORE_PASS' not in output:raise RuntimeError('Missing pass marker: '+case.name)
            marker=next(l for l in output.splitlines() if 'CORE_PASS' in l)
            print(mode,case.name,marker,flush=True);results[mode+'/'+case.name]={'status':'PASS','seconds':round(seconds,2),'result':marker}
    suffix=('_nopred' if args.no_predict else '')+('_cache' if args.cache else '')+('_'+args.case if args.case else '')
    if not results:raise RuntimeError('No tests selected; no PASS summary written')
    summary.write_text(json.dumps(results,indent=2))
if __name__=='__main__':main()
