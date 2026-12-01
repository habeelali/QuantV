"""Convert the real-UART interrupt firmware to BRAM initialization and markers."""
import json,pathlib,struct
ROOT=pathlib.Path(__file__).resolve().parents[1]
p=ROOT/'build/privilege'
blob=(p/'interrupts_bd.text.bin').read_bytes();blob+=b'\0'*((-len(blob))%4)
assert len(blob)<0x3000, 'Program overlaps tohost at 0x13000'
data=struct.unpack('<'+'I'*(len(blob)//4),blob)
(p/'interrupts_bd.coe').write_text('memory_initialization_radix=16;\nmemory_initialization_vector=\n'+',\n'.join(f'{v:08x}' for v in data)+';\n')
symbols={row.split()[2]:int(row.split()[0],16) for row in (p/'interrupts_bd.symbols').read_text().splitlines() if len(row.split())==3}
(p/'interrupts_bd_pass_pc.txt').write_text(str(symbols['pass_loop']))
print('IRQ_BOOT_PREPARED',len(blob),'bytes pass PC',hex(symbols['pass_loop']))
