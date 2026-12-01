"""Pinned upstream musl/BusyBox source archives for an RV32IMA static rootfs."""
import hashlib,json,pathlib,urllib.request
ROOT=pathlib.Path(__file__).resolve().parents[1];DEST=ROOT/'build/downloads';DEST.mkdir(parents=True,exist_ok=True)
SOURCES=[('musl-1.2.5.tar.gz','https://musl.libc.org/releases/musl-1.2.5.tar.gz','a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4'),
         ('busybox-1.37.0.tar.bz2','https://busybox.net/downloads/busybox-1.37.0.tar.bz2','3311dff32e746499f4df0d5df04d7eb396382d7e108bb9250e7b519b837043a4')]
rows=[]
for name,url,expected in SOURCES:
    p=DEST/name
    if not p.exists():
        print('Downloading',url,flush=True)
        with urllib.request.urlopen(url,timeout=60) as src,p.open('wb') as out:
            while data:=src.read(1024*1024):out.write(data)
    actual=hashlib.sha256(p.read_bytes()).hexdigest();assert actual==expected,name
    rows.append(dict(file=name,url=url,sha256=actual))
(ROOT/'reports/rootfs_sources.json').write_text(json.dumps(rows,indent=2))
print('ROOTFS_SOURCE_HASH_PASS')
