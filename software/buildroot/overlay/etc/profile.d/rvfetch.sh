# Login splash (software/buildroot/overlay/usr/bin/rvfetch), interactive shells only.
case "$-" in *i*) [ -x /usr/bin/rvfetch ] && /usr/bin/rvfetch ;; esac
