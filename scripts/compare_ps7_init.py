"""Compare the ps7_init.tcl in bitstream/riscv_soc.xsa against the community
Zynq-7010 one (third_party/ebaz4205-keitetsu/ps7_init.tcl), proc by proc.
DDR and PLL register writes must match exactly; other differences are listed
for review. Writes reports/ps7_init_compare.txt and exits nonzero on a DDR/PLL
mismatch."""
import pathlib,re,sys,zipfile
ROOT=pathlib.Path(__file__).resolve().parents[1]
WRITE=re.compile(r'^\s*(mask_write|mask_poll|mask_delay|mwr_force)\s+(.*)$')
def procs(text):
    out={};name=None
    for line in text.splitlines():
        m=re.match(r'proc\s+(ps7_\w+_data_3_0)\s*\{',line)
        if m:name=m.group(1);out[name]=[];continue
        if name and line.startswith('}'):name=None;continue
        if name:
            w=WRITE.match(line)
            if w:out[name].append(' '.join(w.group(0).split()))
    return out
def main():
    with zipfile.ZipFile(ROOT/'bitstream'/'riscv_soc.xsa') as z:
        ours=procs(z.read('ps7_init.tcl').decode())
    ref=procs((ROOT/'third_party'/'ebaz4205-keitetsu'/'ps7_init.tcl').read_text())
    lines=[];strict_fail=False
    for name in sorted(set(ours)|set(ref)):
        a,b=ref.get(name,[]),ours.get(name,[])
        only_ref=[l for l in a if l not in b];only_ours=[l for l in b if l not in a]
        strict=('ddr' in name or 'pll' in name)
        ok=not only_ref and not only_ours and len(a)==len(b)
        lines.append(f'{name}: {"MATCH" if ok else "DIFF"} ({len(a)} reference writes, {len(b)} ours)')
        lines+=[f'  - ref : {l}' for l in only_ref]+[f'  + ours: {l}' for l in only_ours]
        strict_fail|=strict and not ok
    lines.append('PS7_INIT_DDR_PLL_MATCH' if not strict_fail else 'PS7_INIT_DDR_PLL_MISMATCH')
    (ROOT/'reports'/'ps7_init_compare.txt').write_text('\n'.join(lines)+'\n')
    print('\n'.join(l for l in lines if not l.startswith('  ')))
    sys.exit(1 if strict_fail else 0)
if __name__=='__main__':main()
