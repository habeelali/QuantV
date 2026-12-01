"""Record a completed fast-boot run with hashes of every tested input.
Run after scripts/run_fast_boot.sh; refuses to write a summary without its pass marker.
"""
import argparse,hashlib,json,pathlib,re
ROOT=pathlib.Path(__file__).resolve().parents[1]
MODES={
  'payload':dict(log='fast_boot.log',summary='opensbi_boot.json',marker='BOOT_PASS',
    test='Unmodified OpenSBI v1.6 to checked S-mode SBI payload',
    inputs=['reset.bin','fw_jump.bin','payload.bin','rv32-zynq.dtb']),
  'shell':dict(log='linux_shell_boot.log',summary='linux_shell_boot.json',marker='LINUX_SHELL_PASS',
    test='OpenSBI v1.6 -> Linux 6.12 -> static BusyBox ash; command typed through UART RX interrupt',
    inputs=['reset.bin','fw_jump.bin','Image','rv32-zynq-initrd.dtb','initramfs.cpio']),
  'net':dict(log='linux_net_boot.log',summary='linux_net_boot.json',marker='LINUX_NET_PASS',
    test='Linux 6.12 liteeth driver on the VHDL MII MAC: eth0 up, Linux pings peer (3x64B, 2x1400B), peer pings Linux 3x; '
      'MII PHY/IPv4 peer model checks preamble, FCS, IP and ICMP checksums',
    inputs=['reset.bin','fw_jump.bin','Image','rv32-zynq-initrd.dtb','initramfs.cpio']),
}
for name in ['payload','shell','net']:
    m=dict(MODES[name]);m['log']='axi_'+m['log'];m['summary']='axi_'+m['summary'];m['axi']=True
    m['test']+=' (arbiter, AXI4-Lite bridge and AXI CLINT/PLIC in RTL; DDR/UART/interconnect modeled)'
    MODES['axi_'+name]=m
def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def main():
    parser=argparse.ArgumentParser();parser.add_argument('mode',choices=MODES);args=parser.parse_args()
    mode=MODES[args.mode];log=(ROOT/'reports'/mode['log']).read_text(errors='replace')
    marker=next((l.strip() for l in log.splitlines() if l.startswith(mode['marker'])),None)
    if not marker:raise SystemExit(f"no {mode['marker']} line in reports/{mode['log']}")
    progress=re.findall(r'BOOT_PROGRESS cycles=(\d+) retires=(\d+)',log)
    cycles=int(progress[-1][0]) if progress else None
    work=ROOT/'build'/('fast_boot_axi' if mode.get('axi') else 'fast_boot')
    hashes={f'build/{work.name}/{n}':sha(work/n) for n in ['soc_generated.v']+mode['inputs']}
    hashes.update({str(p.relative_to(ROOT)).replace('\\','/'):sha(p) for p in sorted((ROOT/'rtl').glob('*.vhd'))})
    hashes['sim/boot_main.cpp']=sha(ROOT/'sim'/'boot_main.cpp')
    if args.mode.endswith('shell') or args.mode.endswith('net'):hashes['build/linux/config']=sha(ROOT/'build'/'linux'/'config')
    axi=[l for l in log.splitlines() if l.startswith('AXI_MODEL')]
    summary=dict(status='PASS',test=mode['test'],
      backend='GHDL VHDL synthesis export + Verilator, '+('AXI4-Lite interconnect model: '+axi[0] if axi else 'native memory bus')+', behavioral RAM/UART',
      result=marker,last_progress_cycles=cycles,
      note='Cycle count is the last 1M-cycle progress sample before the marker, not an exact total.',
      sha256=hashes)
    (ROOT/'reports'/mode['summary']).write_text(json.dumps(summary,indent=2))
    print(marker)
if __name__=='__main__':main()
