FBDOOM_VERSION = e52885ff8a4cba99586c33b09339a9a56a69c041
FBDOOM_SITE = $(call github,maximevince,fbDOOM,$(FBDOOM_VERSION))
FBDOOM_LICENSE = GPL-2.0+
# Shareware data, as in Buildroot's doom-wad package (same archive and hash).
FBDOOM_EXTRA_DOWNLOADS = http://www.jbserver.com/downloads/games/doom/misc/shareware/doom19s.zip

define FBDOOM_BUILD_CMDS
	$(MAKE) -C $(@D)/fbdoom CC="$(TARGET_CC)" CROSS_COMPILE="$(TARGET_CROSS)" NOSDL=1 \
		CFLAGS="$(TARGET_CFLAGS) -O2 -DNORMALUNIX -DLINUX -DSNDSERV" \
		LDFLAGS="$(TARGET_LDFLAGS) -Wl,--gc-sections" LIBS="-lm -lc"
	$(UNZIP) -p $(FBDOOM_DL_DIR)/doom19s.zip 'DOOMS_19.[12]' > $(@D)/doom-1.9.zip
	$(UNZIP) -o -d $(@D) $(@D)/doom-1.9.zip DOOM1.WAD
endef

define FBDOOM_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/fbdoom/fbdoom $(TARGET_DIR)/usr/bin/fbdoom
	$(INSTALL) -D -m 0644 $(@D)/DOOM1.WAD $(TARGET_DIR)/usr/share/games/doom/doom1.wad
endef

$(eval $(generic-package))
