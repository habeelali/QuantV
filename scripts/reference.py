"""Independent sequential RV32I interpreter, used only as a verification oracle.
No RTL/control signals are consulted. Trace includes every retired instruction
and every externally accepted store. Unimplemented privilege traps terminate.
"""
MASK=(1<<32)-1
def sx(x,bits): return (x&((1<<(bits-1))-1))-(x&(1<<(bits-1)))
def m_result(op,a,b):
    sa,sb=sx(a,32),sx(b,32)
    if op==0:return (a*b)&MASK
    if op==1:return ((sa*sb)>>32)&MASK
    if op==2:return ((sa*b)>>32)&MASK
    if op==3:return ((a*b)>>32)&MASK
    if op in [4,6]:
        if b==0:q=-1;rem=sa
        else:
            q=(abs(sa)//abs(sb))*(-1 if (sa<0)!=(sb<0) else 1);rem=sa-q*sb
    else:q=a//b if b else MASK;rem=a%b if b else a
    return (q if op in [4,5] else rem)&MASK
def model(program,limit=30000,initial_data=None):
    pc=0x10000;r=[0]*32;mem=dict(initial_data or {});trace=[];stores=[];coverage=set();reservation=None
    code=bytearray(b'\x13\0\0\0'*2048)
    for off,instruction in enumerate(program):code[off*4:off*4+4]=instruction.to_bytes(4,'little')
    for _ in range(limit):
        if pc%4: return trace,stores,pc,0,coverage
        if 0x10000<=pc<0x12000:i=int.from_bytes(code[pc-0x10000:pc-0x10000+4],'little')
        elif 0x20000<=pc<0x22000:i=sum(mem.get(pc+k,0)<<(8*k) for k in range(4))
        else:return trace,stores,pc,1,coverage
        op=i&127;rd=i>>7&31;f=i>>12&7;rs1=i>>15&31;rs2=i>>20&31;f7=i>>25
        a=r[rs1];b=r[rs2];imm=sx(i>>20,12);nxt=(pc+4)&MASK;v=0;wr=False;cause=None
        tag=f'{op:02x}/{f}/{f7:02x}'
        if op==0x37: v=i&0xfffff000;wr=True;tag='lui'
        elif op==0x17:v=pc+(i&0xfffff000);wr=True;tag='auipc'
        elif op in (0x13,0x33):
            y=imm&MASK if op==0x13 else b;sh=y&31;wr=True
            if op==0x33 and f7==1:
                v=m_result(f,a,b);tag='M/'+str(f)
                r[rd]=v if rd else 0;trace.append((pc,i,rd,v));coverage.add(tag);r[0]=0;pc=nxt;continue
            if op==0x33 and f7 not in ([0,32] if f in (0,5) else [0]):cause=2
            if op==0x13 and ((f==1 and f7!=0) or (f==5 and f7 not in [0,32])):cause=2
            sub=op==0x33 and f7==32
            v=[lambda:a-y if sub else a+y,lambda:a<<sh,lambda:int(sx(a,32)<sx(y,32)),
               lambda:int(a<y),lambda:a^y,lambda:(sx(a,32)>>sh) if f7==32 else a>>sh,
               lambda:a|y,lambda:a&y][f]()
            tag=('imm' if op==0x13 else 'reg')+f'/{f}/'+str(int((f in (0,5)) and f7==32))
        elif op in (3,0x23):
            store=op==0x23
            offset=sx(((i>>25)<<5)|((i>>7)&31),12) if store else imm
            addr=(a+offset)&MASK;width=1<<(f&3)
            if f not in ([0,1,2] if store else [0,1,2,4,5]):cause=2
            elif addr%width:cause=6 if store else 4
            elif not(0x20000<=addr<0x22000 or 0x10000<=addr<0x12000):cause=7 if store else 5
            elif store:
                reservation=None
                for k in range(width):
                    if addr<0x20000:code[addr-0x10000+k]=b>>(8*k)&255
                    else:mem[addr+k]=b>>(8*k)&255
                stores.append((addr&~3,(b<<((addr&3)*8))&MASK,((1<<width)-1)<<(addr&3)))
            else:
                v=int.from_bytes(code[addr-0x10000:addr-0x10000+width],'little') if addr<0x20000 else sum(mem.get(addr+k,0)<<(8*k) for k in range(width))
                if f<4:v=sx(v,width*8)
                wr=True
            tag=('store' if store else 'load')+str(f)
        elif op==0x2f:
            amo=i>>27;wr=True;addr=a
            operations=[0,1,2,3,4,8,12,16,20,24,28]
            if f!=2 or amo not in operations or (amo==2 and rs2!=0):cause=2
            elif addr%4:cause=4 if amo==2 else 6
            elif not(0x10000<=addr<0x12000 or 0x20000<=addr<0x22000):cause=5 if amo==2 else 7
            else:
                old=int.from_bytes(code[addr-0x10000:addr-0x10000+4],'little') if addr<0x20000 else sum(mem.get(addr+k,0)<<(8*k) for k in range(4))
                v=old;write=None
                if amo==2:reservation=addr
                elif amo==3:
                    v=0 if reservation==addr else 1
                    if v==0:write=b
                    reservation=None
                else:
                    reservation=None
                    write={0:lambda:old+b,1:lambda:b,4:lambda:old^b,8:lambda:old|b,12:lambda:old&b,
                      16:lambda:old if sx(old,32)<sx(b,32) else b,20:lambda:old if sx(old,32)>sx(b,32) else b,
                      24:lambda:min(old,b),28:lambda:max(old,b)}[amo]()&MASK
                if write is not None:
                    for k in range(4):
                        if addr<0x20000:code[addr-0x10000+k]=write>>(8*k)&255
                        else:mem[addr+k]=write>>(8*k)&255
                    stores.append((addr,write,15))
            tag='A/'+str(amo)
        elif op==0x63:
            offset=sx(((i>>31)<<12)|((i>>7&1)<<11)|((i>>25&63)<<5)|(i>>8&15)<<1,13)
            tests={0:a==b,1:a!=b,4:sx(a,32)<sx(b,32),5:sx(a,32)>=sx(b,32),6:a<b,7:a>=b}
            if f not in tests:cause=2
            elif tests[f]:nxt=(pc+offset)&MASK
            tag=f'branch{f}/{int(tests.get(f,False))}'
        elif op==0x6f:
            offset=sx((i>>31<<20)|((i>>12&255)<<12)|((i>>20&1)<<11)|((i>>21&1023)<<1),21)
            v=pc+4;wr=True;nxt=(pc+offset)&MASK;tag='jal'
        elif op==0x67:
            if f:cause=2
            v=pc+4;wr=True;nxt=(a+imm)&0xfffffffe;tag='jalr'
        elif op==15:
            if f not in [0,1]:cause=2
            tag='fence_i' if f==1 else 'fence'
            if f==1:reservation=None
        else:cause=11 if i==0x73 else 3 if i==0x100073 else 2
        if cause is None and nxt%4:cause=0
        if cause is not None:return trace,stores,pc,cause,coverage
        v&=MASK
        if wr and rd:r[rd]=v
        trace.append((pc,i,rd if wr else 0,v));coverage.add(tag);r[0]=0;pc=nxt
    raise RuntimeError('reference timeout')
