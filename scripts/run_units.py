import os,pathlib,subprocess,json,random
from reference import m_result
from gen_mmu_tests import generate as generate_mmu
ROOT=pathlib.Path(__file__).resolve().parents[1]
BIN=pathlib.Path(os.environ.get('VIVADO_BIN',r'C:\Xilinx\Vivado\2024.2\bin'))
WORK=ROOT/'build'/'units'
def run(tool,args,log):
    p=subprocess.run([str(BIN/(tool+'.bat'))]+[str(a) for a in args],cwd=WORK,capture_output=True,text=True,timeout=180)
    out=p.stdout+p.stderr;(ROOT/'reports'/log).write_text(out,encoding='utf-8')
    if p.returncode or any(s in out for s in ['ERROR:','Failure:','Fatal:']):raise RuntimeError(out[-2500:])
    return out
def main():
    (ROOT/'reports'/'units.json').unlink(missing_ok=True)
    WORK.mkdir(parents=True,exist_ok=True);results={}
    edge=[0,1,2,3,7,31,0x7fffffff,0x80000000,0x80000001,0xfffffffe,0xffffffff,0xffff0000,0x10000]
    pairs=[(a,b) for a in edge for b in edge];rng=random.Random(0x4d)
    pairs += [(rng.getrandbits(32),rng.getrandbits(32)) for _ in range(500)]
    (WORK/'muldiv.txt').write_text(''.join(f'{op:02x} {a:08x} {b:08x} {m_result(op,a,b):08x}\n' for op in range(8) for a,b in pairs))
    memory=[0xa5a55a5a]*8;reservation=None;rows=[]
    requests=[(2,0,0,0,0,0),(3,0,0x80000000,0,0,0),(3,0,0,0,0,0),
      (2,0,0,0,0,0),(3,0,7,1,0,0),(2,0,0,0,1,0),(3,0,7,0,0,0)]
    for n in range(500):
        requests.append((rng.choice([0,1,2,3,4,8,12,16,20,24,28]),rng.randrange(8),rng.getrandbits(32),
          int(n%19==0),int(n%23==0),int(n%29==0)))
        if n%11==0:requests.extend([(2,1,0,0,0,0),(3,1,n,0,0,0)])
    signed=lambda v:v if v<0x80000000 else v-0x100000000
    for op,index,value,inv,re,we in requests:
        if inv:reservation=None
        old=memory[index];result=old;error=0;nr=0;nw=0;write=0
        if op==3:
            if reservation==index:
                nw=1;write=value;result=0;error=we
                if not we:memory[index]=value
            else:result=1
            reservation=None
        else:
            nr=1;error=re
            if re:reservation=None
            elif op==2:reservation=index
            else:
                reservation=None;nw=1;error=we
                write={0:lambda:old+value,1:lambda:value,4:lambda:old^value,8:lambda:old|value,12:lambda:old&value,
                  16:lambda:min([old,value],key=signed),20:lambda:max([old,value],key=signed),24:lambda:min(old,value),28:lambda:max(old,value)}[op]()&0xffffffff
                if not we:memory[index]=write
        rows.append(f'{op:02x} {0x20000+index*4:08x} {value:08x} {inv:02x} {re:02x} {we:02x} {result:08x} {error:02x} {nr:02x} {nw:02x} {write:08x} {memory[index]:08x}\n')
    (WORK/'atomic.txt').write_text(''.join(rows))
    generate_mmu(WORK/'mmu.txt')
    sources=['rtl/rv32_pkg.vhd','rtl/rv32_predictor.vhd','rtl/rv32_cache.vhd','rtl/rv32_muldiv.vhd','rtl/rv32_atomic.vhd','rtl/rv32_csr.vhd','rtl/rv32_pmp.vhd','rtl/rv32_mmu.vhd','rtl/rv32_eth_mac.vhd','rtl/rv32_fb_stream.vhd','sim/tb_predictor.vhd','sim/tb_cache.vhd','sim/tb_muldiv.vhd','sim/tb_atomic.vhd','sim/tb_csr.vhd','sim/tb_pmp.vhd','sim/tb_mmu.vhd','sim/tb_eth.vhd','sim/tb_fb_stream.vhd']
    run('xvhdl',['--2008']+[ROOT/s for s in sources],'units_compile.log')
    for unit in ['predictor','cache','muldiv','atomic','csr','pmp','mmu','eth','fb_stream']:
        run('xelab',['tb_'+unit,'-s',unit],'unit_'+unit+'_elaborate.log')
        out=run('xsim',[unit,'-runall'],'unit_'+unit+'.log')
        marker=next((l for l in out.splitlines() if unit.upper()+'_PASS' in l),None)
        if not marker:raise RuntimeError(out)
        results[unit]=dict(status='PASS',result=marker);print(marker)
    (ROOT/'reports'/'units.json').write_text(json.dumps(results,indent=2))
if __name__=='__main__':main()
