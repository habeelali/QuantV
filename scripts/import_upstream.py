import hashlib,json,pathlib
from reference import model
ROOT=pathlib.Path(__file__).resolve().parents[1]
def words(blob):
    blob+=bytes((-len(blob))%4)
    return [int.from_bytes(blob[i:i+4],'little') for i in range(0,len(blob),4)]
def main():
    results={}
    for code in sorted((ROOT/'build'/'upstream').glob('*.text.bin')):
        name=code.name.removesuffix('.text.bin');raw=code.read_bytes();data=code.with_name(name+'.data.bin').read_bytes()
        initial={0x20000+i:b for i,b in enumerate(data)}
        trace,stores,pc,cause,cov=model(words(raw),initial_data=initial)
        assert cause==3,(name,hex(pc),cause)
        # The upstream success macro must have set x31=1 before EBREAK.
        assert [v for _,_,rd,v in trace if rd==31][-1]==1,name
        d=ROOT/'build'/'vectors'/('upstream_'+name);d.mkdir(parents=True,exist_ok=True)
        (d/'program.hex').write_text(''.join(f'{v:08x}\n' for v in words(raw)))
        (d/'data.hex').write_text(''.join(f'{v:08x}\n' for v in words(data)))
        (d/'expected.txt').write_text(f'{pc:08x} {cause:08x}\n'+''.join(f'{p:08x} {i:08x} {rd:02x} {v:08x}\n' for p,i,rd,v in trace))
        (d/'stores.txt').write_text(''.join(f'{a:08x} {v:08x} {w:x}\n' for a,v,w in stores))
        results[name]={'retirements':len(trace),'stores':len(stores),'elf_sha256':hashlib.sha256(code.with_name(name+'.elf').read_bytes()).hexdigest()}
    (ROOT/'reports'/'upstream_vectors.json').write_text(json.dumps(results,indent=2));print('Built',len(results),'upstream RV32UI test images')
if __name__=='__main__':main()
