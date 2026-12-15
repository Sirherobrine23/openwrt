# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

UBI_START_ADDR	:= 0x80000
TARGET_DIR	:=
LOADER_NAME	:= mikrotik-loader

ifeq ($(TARGET_DIR),)
TARGET_DIR	:= $(KDIR)
endif

LOADER_ELF	:= $(TARGET_DIR)/$(LOADER_NAME).elf
LOADER_YAFFS	:= $(TARGET_DIR)/$(LOADER_NAME).yaffs

PKG_NAME	:= mikrotik-loader
PKG_BUILD_DIR	:= $(KDIR)/$(PKG_NAME)

.PHONY: loader-compile loader.elf loader.yaffs download prepare compile install clean

$(PKG_BUILD_DIR)/.prepared:
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
	touch $@

loader-compile: $(PKG_BUILD_DIR)/.prepared
	$(MAKE) -C $(PKG_BUILD_DIR) \
		CROSS_COMPILE="$(TARGET_CROSS)" \
		UBI_START_ADDR=$(UBI_START_ADDR) \
		clean all

$(PKG_BUILD_DIR)/loader.yaffs: $(PKG_BUILD_DIR)/loader.elf
	head -c 1048576 /dev/zero | tr '\000' '\377' > $@
	$(STAGING_DIR_HOST)/bin/yafut \
		-d $@ \
		-T -E -P -S -L \
		-C 2048 \
		-B 128k \
		-w \
		-i $< \
		-o kernel \
		-m 0755
	truncate -s 524288 $@

loader.elf: $(PKG_BUILD_DIR)/loader.elf
	$(CP) $< $(LOADER_ELF)

loader.yaffs: $(PKG_BUILD_DIR)/loader.yaffs
	$(CP) $< $(LOADER_YAFFS)

download:
prepare: $(PKG_BUILD_DIR)/.prepared
compile: loader-compile
install:

clean:
	rm -rf $(PKG_BUILD_DIR)
