FBVNC_VERSION = 1.0
FBVNC_SITE = $(BR2_EXTERNAL_RV32_PATH)/fbvnc
FBVNC_SITE_METHOD = local
FBVNC_LICENSE = MIT
FBVNC_DEPENDENCIES = libvncserver

define FBVNC_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -o $(@D)/fbvnc $(@D)/fbvnc.c -lvncserver
endef

define FBVNC_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/fbvnc $(TARGET_DIR)/usr/bin/fbvnc
endef

$(eval $(generic-package))
