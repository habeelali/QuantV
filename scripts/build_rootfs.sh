#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec > >(tee reports/rootfs_build.log) 2>&1
root_dir="$PWD"
cache_dir="${RV32_LINUX_CACHE:-$HOME/.cache/quantv}"
mkdir -p "$cache_dir" build/rootfs
if [[ ! -d "$cache_dir/musl-1.2.5" ]]; then tar -xzf build/downloads/musl-1.2.5.tar.gz -C "$cache_dir";fi
if [[ ! -d "$cache_dir/busybox-1.37.0" ]]; then tar -xjf build/downloads/busybox-1.37.0.tar.bz2 -C "$cache_dir";fi
mkdir -p "$cache_dir/build-musl-rv32" "$cache_dir/sysroot-rv32" "$cache_dir/toolchain/bin"
cd "$cache_dir/build-musl-rv32"
if [[ ! -f config.mak ]]; then
  CC='riscv64-unknown-elf-gcc -march=rv32ima -mabi=ilp32' CROSS_COMPILE=riscv64-unknown-elf- \
    ../musl-1.2.5/configure --target=riscv32-linux-musl --prefix="$cache_dir/sysroot-rv32" --disable-shared
fi
make -j "${JOBS:-2}"
make install
sh "$cache_dir/musl-1.2.5/tools/musl-gcc.specs.sh" "$cache_dir/sysroot-rv32/include" "$cache_dir/sysroot-rv32/lib" /lib/ld-musl-riscv32.so.1 > "$cache_dir/sysroot-rv32/lib/musl-gcc.specs"
# The bare-metal GCC driver supplies non-PIE crtbegin/end and a libgloss default.
# Userspace is static; use musl's CRT and libc with the compatible RV32IA libgcc.
sed -i 's/crtbeginS.o/crtbegin.o/g;s/crtendS.o/crtend.o/g' "$cache_dir/sysroot-rv32/lib/musl-gcc.specs"
python3 - "$cache_dir/sysroot-rv32/lib/musl-gcc.specs" <<'PY'
import pathlib,sys
p=pathlib.Path(sys.argv[1]);s=p.read_text().split('*esp_link:')[0]
s=s.replace('*link:\n','*link:\n-melf32lriscv ')
p.write_text(s+'*lib:\n-lc\n\n')
PY
make -C "$cache_dir/linux-6.12" O="$cache_dir/build-linux-6.12" ARCH=riscv INSTALL_HDR_PATH="$cache_dir/sysroot-rv32" headers_install
cat > "$cache_dir/toolchain/bin/rv32-linux-musl-gcc" <<EOF
#!/bin/sh
exec riscv64-unknown-elf-gcc -march=rv32ima -mabi=ilp32 -D__linux__=1 -D__unix__=1 -specs="$cache_dir/sysroot-rv32/lib/musl-gcc.specs" "\$@"
EOF
chmod +x "$cache_dir/toolchain/bin/rv32-linux-musl-gcc"
for tool in ar nm objcopy objdump ranlib strip;do
  printf '#!/bin/sh\nexec riscv64-unknown-elf-%s "$@"\n' "$tool" > "$cache_dir/toolchain/bin/rv32-linux-musl-$tool"
  chmod +x "$cache_dir/toolchain/bin/rv32-linux-musl-$tool"
done
printf '#!/bin/sh\nexec riscv64-unknown-elf-ld -melf32lriscv "$@"\n' > "$cache_dir/toolchain/bin/rv32-linux-musl-ld"
chmod +x "$cache_dir/toolchain/bin/rv32-linux-musl-ld"
cd "$cache_dir/busybox-1.37.0"
if [[ ! -f .config ]];then
  make allnoconfig
  python3 - <<'PY'
import pathlib
p=pathlib.Path('.config');s=p.read_text()
options=['STATIC','ASH','SH_IS_ASH','ASH_JOB_CONTROL','ASH_ALIAS','ASH_ECHO','ASH_PRINTF','ASH_TEST','ASH_GETOPTS','ASH_CMDCMD','FEATURE_SH_MATH','FEATURE_SH_MATH_64',
         'CAT','ECHO','PRINTF','UNAME','LS','MKDIR','MOUNT','FEATURE_MOUNT_FLAGS','SLEEP','TRUE','FALSE','TEST','FEATURE_TEST_64','PS','FEATURE_PS_LONG','DMESG','CTTYHACK','SETSID']
for option in options:s=s.replace('# CONFIG_'+option+' is not set','CONFIG_'+option+'=y')
p.write_text(s)
PY
fi
sed -i 's/# CONFIG_LFS is not set/CONFIG_LFS=y/' .config
# Networking applets (also applied to an existing .config).
for option in IFCONFIG FEATURE_IFCONFIG_STATUS ROUTE PING FEATURE_FANCY_PING FLOAT_DURATION NC NETSTAT HOSTNAME;do
  sed -i "s/# CONFIG_${option} is not set/CONFIG_${option}=y/" .config
done
yes '' | make oldconfig >/dev/null || [[ "${PIPESTATUS[1]}" == 0 ]]
make -j "${JOBS:-2}" CROSS_COMPILE="$cache_dir/toolchain/bin/rv32-linux-musl-" ARCH=riscv
make CONFIG_PREFIX="$cache_dir/rootfs-rv32" CROSS_COMPILE="$cache_dir/toolchain/bin/rv32-linux-musl-" ARCH=riscv install
mkdir -p "$cache_dir/rootfs-rv32/"{dev,proc,sys,tmp,root}
cat > "$cache_dir/rootfs-rv32/init" <<'EOF'
#!/bin/sh
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
echo RV32_LINUX_USERSPACE_READY
exec setsid cttyhack /bin/sh
EOF
chmod +x "$cache_dir/rootfs-rv32/init"
[[ -c "$cache_dir/rootfs-rv32/dev/console" ]] || mknod "$cache_dir/rootfs-rv32/dev/console" c 5 1
[[ -c "$cache_dir/rootfs-rv32/dev/null" ]] || mknod "$cache_dir/rootfs-rv32/dev/null" c 1 3
cd "$cache_dir/rootfs-rv32"
find . -print0 | cpio --null -o -H newc --owner=0:0 > "$root_dir/build/rootfs/initramfs.cpio"
cp bin/busybox "$root_dir/build/rootfs/busybox"
riscv64-unknown-elf-readelf -h bin/busybox > "$root_dir/reports/busybox_elf.txt"
cp "$cache_dir/busybox-1.37.0/.config" "$root_dir/build/rootfs/busybox.config"
cp "$cache_dir/musl-1.2.5/COPYRIGHT" "$root_dir/software/licenses/musl-COPYRIGHT"
cp "$cache_dir/busybox-1.37.0/LICENSE" "$root_dir/software/licenses/BusyBox-LICENSE"
sha256sum "$root_dir/build/rootfs/initramfs.cpio" "$root_dir/build/rootfs/busybox" > "$root_dir/reports/rootfs_sha256.txt"
echo 'ROOTFS_BUILD_PASS; runtime not yet verified'
