"""Independent Sv32 oracle/fixtures; does not use RTL control signals/TLB state."""
import pathlib,random
ROOT=pathlib.Path(__file__).resolve().parents[1]
MASK=(1<<34)-1
class Suite:
    def __init__(self):
        self.lines=[];self.memory={};self.pmp=[(0,0)]*8;self.fault=(0,0);self.tests=0
        self.config(0,0xffffffff,0x1f)
    def emit(self,s):self.lines.append(s+'\n')
    def memory_write(self,a,v):self.memory[a]=v;self.emit(f'00 {a:08x} {v:08x}')
    def config(self,index,a,cfg):self.pmp[index]=(a,cfg);self.emit(f'01 {index:02x} {a:08x} {cfg:02x}')
    def flush(self):self.emit('02')
    def error(self,a=0,flags=0):self.fault=(a,flags);self.emit(f'03 {a:08x} {flags:02x}')
    def verify(self,a):self.emit(f'04 {a:08x} {self.memory.get(a,0):08x}')
    def allowed(self,a,size,kind,priv):
        end=a+(1<<size)-1
        if end>MASK:return False
        for index,(reg,cfg) in enumerate(self.pmp):
            mode=cfg>>3&3;low=high=0
            if mode==1:low=(self.pmp[index-1][0]<<2) if index else 0;high=reg<<2
            elif mode==2:low=reg<<2;high=low+4
            elif mode==3:
                count=0
                while count<32 and (reg>>count)&1:count+=1
                length=1<<min(count+3,34);low=(reg<<2)&~(length-1);high=low+length
            if high>low and a<high and end>=low:
                permitted=(priv==3 and not cfg&128) or [bool(cfg&4),bool(cfg&1),bool(cfg&2),cfg&3==3][kind]
                return low<=a and end<high and permitted
        return priv==3
    def reference(self,port,va,satp,priv,kind,size,atomic,flags):
        reads=writes=0
        def target(pa):
            return pa<1<<32 and self.allowed(pa,size,kind,priv) and (not atomic or pa&0xfff00000==0)
        if not satp>>31 or priv==3:return (va,not target(va),False,reads,writes)
        table=(satp&0x3fffff)<<12
        for level in [1,0]:
            address=table+((va>>(12+10*level))&1023)*4
            if address>=1<<32 or address&0xfff00000 or not self.allowed(address,2,1,1):return 0,True,False,reads,writes
            reads+=1
            if self.fault[0]==address and self.fault[1]&1:return 0,True,False,reads,writes
            pte=self.memory.get(address,0)
            if not pte&1 or pte&6==4:return 0,True,True,reads,writes
            if pte&10:
                if level and pte>>10&1023:return 0,True,True,reads,writes
                user=bool(pte&16);summ=bool(flags&1);mxr=bool(flags&2)
                allowed=(priv!=0 or user) and (priv!=1 or not user or (kind!=0 and summ))
                allowed &= [bool(pte&8),bool(pte&2 or (mxr and pte&8)),bool(pte&4),pte&6==6][kind]
                if not allowed:return 0,True,True,reads,writes
                pa=((pte>>20)<<22)|(va&0x3fffff) if level else ((pte>>10)<<12)|(va&4095)
                if not target(pa):return 0,True,False,reads,writes
                updated=pte|64|(128 if kind>=2 else 0)
                if updated!=pte:
                    if not self.allowed(address,2,2,1):return 0,True,False,reads,writes
                    writes+=1
                    if self.fault[0]==address and self.fault[1]&2:return 0,True,False,reads,writes
                    self.memory[address]=updated
                return pa,False,False,reads,writes
            if level==0 or pte&0xd0:return 0,True,True,reads,writes
            table=(pte>>10)<<12
        raise AssertionError()
    def request(self,port=1,va=0x40000000,satp=0x80000020,priv=1,kind=1,size=2,atomic=0,flags=0,counts=None):
        pa,err,page,reads,writes=self.reference(port,va,satp,priv,kind,size,atomic,flags)
        if counts is not None:reads,writes=counts
        self.emit(f'10 {port:02x} {va:08x} {satp:08x} {priv:02x} {kind:02x} {size:02x} {atomic:02x} {flags:02x} {pa:09x} {int(err):02x} {int(page):02x} {reads:02x} {writes:02x}')
        self.tests+=1
    def mapping(self,pte,root_flags=1,root=0x20000,l0=0x21000):
        self.memory_write(root+0x400,((l0>>12)<<10)|root_flags)
        self.memory_write(l0,pte);self.flush()
def leaf(pa,flags):return ((pa>>12)<<10)|flags
def generate(destination):
    s=Suite();good=leaf(0x24000,0xcf)
    s.request(satp=0,priv=3,va=0x12345678)
    s.request(satp=0x80000020,priv=3,va=0x10000000)
    s.request(satp=0,priv=0,va=0x24000)
    s.request(satp=0,priv=1,va=0x10000000,atomic=1)
    # All permission combinations, including dynamic SUM/MXR and user pages.
    for user in [0,16]:
        for rwx in [0,2,4,6,8,10,12,14]:
            for priv in [0,1]:
                for kind in [0,1,2,3]:
                    for flags in [0,3]:
                        s.mapping(leaf(0x24000,0xc1|user|rwx))
                        s.request(port=0 if kind==0 else 1,priv=priv,kind=kind,flags=flags)
    # A/D updates, then a cached load and a D-bit update on a cached clean entry.
    s.mapping(leaf(0x24000,7));s.request(kind=1);s.verify(0x21000)
    s.request(kind=1,counts=(0,0));s.request(kind=2);s.verify(0x21000)
    s.request(kind=2,counts=(0,0))
    # Independent I/D banks; repeated translations do not read PTE memory.
    s.mapping(good);s.request(port=0,kind=0);s.request(port=1,kind=1)
    s.request(port=0,kind=0,counts=(0,0));s.request(port=1,kind=1,counts=(0,0))
    # Permission changes are rechecked on hits, not cached with privilege state.
    s.mapping(leaf(0x24000,0xd9));s.request(port=0,priv=0,kind=0)
    s.request(port=0,priv=1,kind=0,flags=1,counts=(0,0))
    s.mapping(leaf(0x24000,0xc9));s.request(kind=1,flags=2)
    s.request(kind=1,flags=0,counts=(0,0))
    # ASIDs and global mappings inherited from a nonleaf.
    s.mapping(good);s.request(satp=0x80400020);s.request(satp=0x80800020)
    s.mapping(good,root_flags=0x21);s.request(satp=0x80400020)
    s.request(satp=0x80800020,counts=(0,0));s.flush();s.request(satp=0x80800020)
    # Round-robin replacement: 5 pages exceed a 4-entry bank.
    for index in range(5):s.memory_write(0x21000+index*4,leaf(0x24000+index*4096,0xc7))
    s.flush()
    for index in range(5):s.request(va=0x40000000+index*4096)
    s.request(va=0x40000000)
    # Root superpage, misalignment, invalid/nonleaf encodings.
    s.memory_write(0x20400,leaf(0x00400000,0xcf));s.flush();s.request(va=0x40012340,port=0,kind=0)
    s.memory_write(0x20400,leaf(0x00401000,0xcf));s.flush();s.request()
    for value in [0,4,0x41,0x81,0x11]:
        s.memory_write(0x20400,value);s.flush();s.request()
    s.mapping(((0x22000>>12)<<10)|1);s.request()
    # Unsupported 34-bit physical target and root must fault, never truncate.
    s.mapping(leaf(0x100000000,0xcf));s.request()
    s.flush();s.request(satp=0x80100000)
    s.flush();s.request(satp=0x80010000)
    # Page-table bus failures and failed A/D writes do not allocate.
    s.mapping(leaf(0x24000,7));s.error(0x20400,1);s.request()
    s.error(0x21000,1);s.request();s.error(0x21000,2);s.request(kind=2);s.verify(0x21000)
    s.error();s.request(kind=2);s.verify(0x21000)
    # PMP denies target, PTE read, or the PTE A/D write independently.
    s.config(0,0,0);s.config(1,0xffffffff,0x1f)
    for address,cfg in [(0x24000,0x10),(0x20400,0x10),(0x21000,0x11)]:
        s.config(0,address>>2,cfg);s.mapping(leaf(0x24000,7));s.request(kind=2);s.verify(0x21000)
    s.config(0,0xffffffff,0x1f);s.config(1,0,0)
    # Concurrent I/D misses: D is serviced first, then I, with separate fills.
    s.mapping(good);s.memory_write(0x21004,leaf(0x25000,0xcf));s.flush();s.emit('20');s.tests+=2
    # Flush during leaf-read completion; old response drains but cannot refill.
    s.mapping(good);s.emit(f'21 00021000 {leaf(0x25000,0xcf):08x} 000024000 000025000');s.tests+=2
    destination.parent.mkdir(parents=True,exist_ok=True);destination.write_text(''.join(s.lines))
    return s.tests
if __name__=='__main__':print('MMU vectors:',generate(ROOT/'build'/'units'/'mmu.txt'))
