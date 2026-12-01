#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/downloads
python3 - <<'PY'
import hashlib,json,pathlib,urllib.request
p=pathlib.Path('build/downloads/linux-6.12.tar.xz')
url='https://cdn.kernel.org/pub/linux/kernel/v6.x/'+p.name
if not p.exists():
    print('Downloading',url,flush=True)
    urllib.request.urlretrieve(url,p)
checks=urllib.request.urlopen('https://cdn.kernel.org/pub/linux/kernel/v6.x/sha256sums.asc',timeout=60).read().decode()
expected=next(l.split()[0] for l in checks.splitlines() if l.endswith(' '+p.name))
actual=hashlib.sha256(p.read_bytes()).hexdigest();assert actual==expected, 'Kernel archive hash mismatch'
pathlib.Path('reports/kernel_source.json').write_text(json.dumps(dict(version='6.12',url=url,sha256=actual,checksum_matched=True),indent=2))
print('KERNEL_SOURCE_HASH_PASS',actual,flush=True)
PY
cache_dir="${RV32_LINUX_CACHE:-$HOME/.cache/quantv}"
mkdir -p "$cache_dir"
if [[ ! -f "$cache_dir/linux-6.12/Makefile" ]]; then tar -xJf build/downloads/linux-6.12.tar.xz -C "$cache_dir"; fi
