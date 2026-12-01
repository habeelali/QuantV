#!/bin/sh
# Buildroot post-build: a login on tty1 (the framebuffer console shown over VNC).
set -e
TARGET_DIR="$1"
grep -q '^tty1::' "$TARGET_DIR/etc/inittab" || \
  sed -i '/^# Put a getty on the serial port/i tty1::respawn:/sbin/getty -L tty1 0 linux' "$TARGET_DIR/etc/inittab"
# Board programs from scripts/build_board_apps.sh, when built.
bench="$(dirname "$0")/../../build/board/apps"
if [ -x "$bench/rvbench" ]; then
  install -D -m 0755 "$bench/rvbench" "$TARGET_DIR/usr/bin/rvbench"
  if [ -x "$bench/coremark" ]; then
    install -D -m 0755 "$bench/coremark" "$TARGET_DIR/usr/bin/coremark"
    install -D -m 0644 "$bench/coremark-LICENSE.md" "$TARGET_DIR/usr/share/licenses/coremark/LICENSE.md"
  fi
fi
if [ -x "$bench/boardd" ]; then
  install -D -m 0755 "$bench/boardd" "$TARGET_DIR/usr/bin/boardd"
fi
