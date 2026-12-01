import json,pathlib,random
from reference import model
ROOT=pathlib.Path(__file__).resolve().parents[1]
OUT=ROOT/'build'/'vectors'
def I(op,rd,f,rs,imm):return ((imm&4095)<<20)|(rs<<15)|(f<<12)|(rd<<7)|op
def R(rd,f,a,b,hi=0):return hi<<25|b<<20|a<<15|f<<12|rd<<7|0x33
def S(f,a,b,imm):return ((imm&4095)>>5)<<25|b<<20|a<<15|f<<12|(imm&31)<<7|0x23
def B(f,a,b,imm):return ((imm>>12&1)<<31)|((imm>>5&63)<<25)|(b<<20)|(a<<15)|(f<<12)|((imm>>1&15)<<8)|((imm>>11&1)<<7)|0x63
def J(rd,imm):return ((imm>>20&1)<<31)|((imm>>1&1023)<<21)|((imm>>11&1)<<20)|((imm>>12&255)<<12)|rd<<7|0x6f
def A(rd,op,a,b=0,order=0):return op<<27|order<<25|b<<20|a<<15|2<<12|rd<<7|0x2f
def directed():
    p=[0x00020f37,I(0x13,1,0,0,-1),I(0x13,2,0,0,7),0x800001b7,0x12345217]
    for f in range(8):
        p += [R(4,f,1,2),R(5,f,3,2),I(0x13,6,f,1,31 if f in (1,5) else -9)]
    p += [R(7,0,2,1,32),R(8,5,3,2,32),I(0x13,9,5,3,0x41f),I(0x13,0,0,0,123),R(10,0,0,2)]
    p += [S(2,30,1,0),I(3,11,2,30,0),R(12,0,11,2),S(0,30,3,5),S(1,30,2,6)]
    for f in [0,1,2,4,5]:p += [I(3,13,f,30,0)]
    p += [I(3,14,0,30,1),I(3,14,4,30,3),I(3,14,1,30,2),I(3,14,5,30,2)]
    for f in [0,1,4,5,6,7]:
        for a,b in [(1,1),(1,2),(2,1)]:p += [B(f,a,b,8),I(0x13,15,0,15,1),I(0x13,16,0,16,1)]
    p += [I(0x13,17,0,0,6),I(0x13,17,0,17,-1),B(1,17,0,-4)]
    p += [J(18,8),S(2,30,1,12),I(0x13,19,0,18,12),I(0x67,20,0,19,1),S(2,30,1,16),0x0f,0x100073]
    return p
def random_program(seed):
    rng=random.Random(seed);p=[0x00020f37]
    for reg in range(1,30):p+=[I(0x13,reg,0,0,rng.randrange(-2048,2048))]
    for n in range(350):
        rd=rng.randrange(1,30);a=rng.randrange(0,30);b=rng.randrange(0,30);f=rng.randrange(8);kind=rng.randrange(5)
        if kind==0:p+=[R(rd,f,a,b,32 if f in [0,5] and rng.randrange(2) else 0)]
        elif kind==1:p+=[I(0x13,rd,f,a,(rng.randrange(32)|(0x400 if f==5 and rng.randrange(2) else 0)) if f in [1,5] else rng.randrange(-2048,2048))]
        elif kind==2:
            f=rng.choice([0,1,2]);off=rng.randrange(64)*4
            p+=[S(f,30,b,off),I(3,rd,rng.choice([f,f|4]) if f<2 else f,30,off),R(rd,0,rd,a)]
        elif kind==3:p+=[B(rng.choice([0,1,4,5,6,7]),a,b,8),S(2,30,b,256),I(0x13,rd,0,a,1)]
        else:p+=[J(rd,8),S(2,30,b,260)]
    return p+[0x100073]
def main():
    cases={'directed':directed(),
           'prediction_loop':[0x00020f37,I(0x13,1,0,0,50),I(0x13,2,0,0,0),
              I(0x13,2,0,2,1),I(0x13,1,0,1,-1),B(1,1,0,-8),S(2,30,2,0),0x100073],
           # Both calls follow FENCE.I (the ISA orders stores before fetch only
           # through it; an out-of-order core fetches ahead of uncommitted stores).
           # Keep the warmed target at I$ index 0 while modifying/calling from
           # indices 2/3. This detects broken invalidation even with a tiny I$.
           # The routine sits at 0x20010 (I$ line index 1 in the 4-line test cache)
           # so fetch run-ahead past the final EBREAK cannot evict its stale copy.
           'self_modify':[0x00020f37,0x00128337,I(0x13,6,0,6,0x293),S(2,30,6,16),
              0x000083b7,I(0x13,7,0,7,0x67),S(2,30,7,20),0x00228337,
              I(0x13,6,0,6,0x293),I(0x13,5,0,0,0),0x100f,I(0x67,1,0,30,16),
              S(2,30,6,16),0x100f,I(0x67,1,0,30,16),0x100073]}
    p=[0x00020f37,0x800000b7,I(0x13,2,0,0,-1),I(0x13,3,0,0,7)]
    for f in range(8):
        p += [R(4,f,1,2,1),R(5,f,4,3,1),R(6,f,1,0,1),R(7,f,2,3,1),
              S(2,30,5,f*4),I(3,8,2,30,f*4),R(9,f,8,7,1)]
    cases['m_directed']=p+[0x100073]
    p=[0x00020f37,0x800000b7,I(0x13,2,0,0,-1),S(2,30,1,0)]
    for op in [0,1,4,8,12,16,20,24,28]:p += [A(3,op,30,2,3),R(4,0,3,1),I(3,5,2,30,0)]
    p += [A(6,2,30),A(7,3,30,1),A(8,3,30,2),A(9,2,30),S(2,30,2,4),A(10,3,30,1),
          A(11,2,30),0x100f,A(12,3,30,2),A(0,0,30,1),I(3,13,2,30,0),0x100073]
    cases['a_directed']=p
    # Out-of-order load slot: a missing load followed at once by an AMO, an
    # LR/SC pair, a store, an M op on the loaded value and a dependent add.
    p=[0x00020f37,I(0x13,1,0,0,5),I(0x13,2,0,0,9),S(2,30,2,64),S(2,30,1,128),S(2,30,2,192)]
    for off in (64,128,192):
        p += [I(3,5,2,30,off),A(6,0,30,1),I(3,7,2,30,off+4),A(8,2,30),A(9,3,30,2),
              I(3,10,2,30,off),S(2,30,10,off+8),I(3,11,2,30,off),R(12,0,11,2,1),R(13,0,12,11),
              I(3,14,2,30,off),I(0x13,15,0,14,1),I(0x13,14,0,0,3)]
    cases['ooo_slot']=p+[0x100073]
    rng=random.Random(0x41);p=[0x00020f37]
    for reg in range(1,30):p += [I(0x13,reg,0,0,rng.randrange(-2048,2048))]
    for n in range(200):
        rd=rng.randrange(1,30);b=rng.randrange(0,30)
        p += [A(rd,rng.choice([0,1,4,8,12,16,20,24,28]),30,b,rng.randrange(4))]
        if n%5==0:p += [A(rd,2,30),R(b,0,rd,b),A(rd,3,30,b)]
    cases['a_random']=p+[0x100073]
    for seed in range(2):
        rng=random.Random(seed+333);p=[0x00020f37]
        for reg in range(1,30):p += [I(0x13,reg,0,0,rng.randrange(-2048,2048))]
        for n in range(200):
            rd,a,b=[rng.randrange(0,30) for _ in range(3)]
            p += [R(rd,rng.randrange(8),a,b,1),R(rd,0,rd,a)]
            if n%11==0:p += [S(2,30,rd,(n%16)*4),I(3,rd,2,30,(n%16)*4)]
        cases['m_random_'+str(seed)]=p+[0x100073]
    for seed in range(4):cases[f'random_{seed}']=random_program(seed)
    for name,tail in {
      'illegal':[0xffffffff], 'ecall':[0x73], 'load_misaligned':[I(3,1,2,30,1)],
      'store_misaligned':[S(1,30,1,1)],'load_access':[I(3,1,2,0,0)],
      'store_access':[S(2,0,1,0)], 'jump_misaligned':[J(1,2)],
      'fetch_access':[0x000301b7,I(0x67,0,0,3,0)],
      'illegal_shift':[I(0x13,1,1,0,0x20)],'illegal_funct7':[R(1,0,0,0,2)]}.items():
        cases[name]=[0x00020f37,I(0x13,1,0,0,17)]+tail+[S(2,30,1,4),0x100073]
    for name,tail in {'lr_misaligned':[I(0x13,30,0,30,1),A(1,2,30)],
      'amo_misaligned':[I(0x13,30,0,30,1),A(1,0,30,2)],
      'lr_access':[A(1,2,0)],'amo_access':[A(1,0,0,2)],
      'lr_mmio':[0x10000f37,A(1,2,30)],'sc_mmio':[0x10000f37,A(1,3,30,2)],
      'illegal_lr_rs2':[A(1,2,30,2)],'illegal_amo':[A(1,31,30,2)],
      'illegal_amo_misaligned':[I(0x13,30,0,30,1),A(1,31,30,2)]}.items():
        cases[name]=[0x00020f37]+tail+[0x100073]
    summary={};coverage=set()
    for name,p in cases.items():
        trace,stores,pc,cause,cov=model(p);coverage|=cov;d=OUT/name;d.mkdir(parents=True,exist_ok=True)
        (d/'program.hex').write_text(''.join(f'{i:08x}\n' for i in p))
        (d/'data.hex').write_text('')
        (d/'expected.txt').write_text(f'{pc:08x} {cause:08x}\n'+''.join(f'{pc:08x} {i:08x} {rd:02x} {v:08x}\n' for pc,i,rd,v in trace))
        (d/'stores.txt').write_text(''.join(f'{a:08x} {v:08x} {w:x}\n' for a,v,w in stores))
        summary[name]=dict(retirements=len(trace),stores=len(stores),fault_pc=f'{pc:08x}',fault_cause=cause)
    (ROOT/'reports'/'vector_manifest.json').write_text(json.dumps(dict(cases=summary,coverage=sorted(coverage)),indent=2))
    print(f'Generated {len(cases)} cases, {sum(v["retirements"] for v in summary.values())} expected retirements')
if __name__=='__main__':main()
