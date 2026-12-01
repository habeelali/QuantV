RVSTREAM_VERSION = 1.0
RVSTREAM_SITE = $(BR2_EXTERNAL_RV32_PATH)/rvstream
RVSTREAM_SITE_METHOD = local
RVSTREAM_LICENSE = MIT
RVSTREAM_DEPENDENCIES = xlib_libX11 xlib_libXext xlib_libXdamage xlib_libXfixes xlib_libXtst

define RVSTREAM_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -o $(@D)/xfbsync $(@D)/xfbsync.c \
		-lXdamage -lXfixes -lXext -lX11
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -o $(@D)/rvinput $(@D)/rvinput.c -lXtst -lXext -lX11
endef

define RVSTREAM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/xfbsync $(TARGET_DIR)/usr/bin/xfbsync
	$(INSTALL) -D -m 0755 $(@D)/rvinput $(TARGET_DIR)/usr/bin/rvinput
endef

$(eval $(generic-package))
