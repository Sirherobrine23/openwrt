# SPDX-License-Identifier: GPL-2.0-only

CROSS_COMPILE ?= arm-openwrt-linux-muslgnueabi-
CC := $(CROSS_COMPILE)gcc
LD := $(CROSS_COMPILE)ld
OBJCOPY := $(CROSS_COMPILE)objcopy
SIZE := $(CROSS_COMPILE)size

UBI_START_ADDR ?= 0x80000

CFLAGS := -mcpu=cortex-a7 -marm -Os -ffreestanding -fno-builtin \
	  -fno-stack-protector -fno-pie -fno-pic -fno-common \
	  -ffunction-sections -fdata-sections -Wall -Wextra \
	  -DUBI_START_ADDR=$(UBI_START_ADDR)

ASFLAGS := -mcpu=cortex-a7 -marm

LDFLAGS := -T loader.lds --gc-sections -nostdlib -static --build-id=none \
	   -z noexecstack --no-warn-rwx-segments

OBJS := start.o uart.o util.o snfi_nand.o ubi.o fdt.o gunzip.o main.o

all: loader.elf

%.o: %.S
	$(CC) $(ASFLAGS) -c -o $@ $<

%.o: %.c
	$(CC) $(CFLAGS) -c -o $@ $<

loader-raw.elf: $(OBJS) loader.lds
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	$(SIZE) $@

# RouterBOOT loads ELF segments offset from DRAM base (0x80000000), so
# shift VMA/LMA from 0x88000000 to 0x08000000 (matching routerboot-elf).
loader.elf: loader-raw.elf
	$(OBJCOPY) --strip-all --change-addresses=-0x80000000 $< $@

clean:
	rm -f $(OBJS) loader-raw.elf loader.elf

.PHONY: all clean
