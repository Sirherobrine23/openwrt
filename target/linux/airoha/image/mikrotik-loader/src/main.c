/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Minimal UBI/FIT chainloader for Airoha EN7523 MikroTik boards.
 *
 * Memory map (512 MiB DRAM: 0x80000000 - 0x9fffffff):
 *   0x80000000 - 0x801fffff : 2 MiB reserved by firmware boot chain
 *   0x80208000 - 0x82ffffff : Decompressed Linux Image (~46 MiB max)
 *   0x83000000 - 0x83ffffff : Loaded FDT (DTB)
 *   0x84000000 - 0x840fffff : FIT header buffer (max 1 MiB)
 *   0x84100000 - 0x87ffffff : Compressed kernel buffer (~63 MiB max)
 *   0x88000000 - 0x88ffffff : Loader code + BSS
 *   0x8f000000              : Loader stack (grows down)
 */
#include "types.h"
#include "uart.h"
#include "snfi_nand.h"
#include "ubi.h"
#include "fdt.h"
#include "gunzip.h"

#ifndef UBI_START_ADDR
#define UBI_START_ADDR		0x80000U
#endif

#define DEFAULT_KERNEL_LOAD	0x80208000U
#define KERNEL_MAX_SIZE		(46U * 1024U * 1024U)
#define DTB_LOAD_ADDR		0x83000000U
#define DTB_MAX_SIZE		(1U * 1024U * 1024U)
#define FIT_HDR_BUF_ADDR	0x84000000U
#define FIT_HDR_MAX_SIZE	(1U * 1024U * 1024U)
#define COMP_BUF_ADDR		0x84100000U
#define COMP_MAX_SIZE		(32U * 1024U * 1024U)

extern void boot_linux(u32 entry, u32 dtb_addr);

static void die(const char *msg)
{
	uart_puts("FATAL: ");
	uart_puts(msg);
	uart_putc('\n');
	for (;;)
		;
}

void main(void)
{
	struct fit_image_info kinfo, dinfo;
	u8 *fit_hdr = (u8 *)FIT_HDR_BUF_ADDR;
	u32 fit_hdr_size = 0;

	uart_puts("\nAiroha EN7523 MikroTik FIT/UBI loader\n");

	if (nand_init())
		die("SPI-NAND init failed");

	if (ubi_mount_volume(UBI_START_ADDR, "fit"))
		die("failed to mount UBI volume 'fit'");

	/* Read first 64 bytes of FIT header to learn FDT totalsize */
	if (ubi_read(0, 64, fit_hdr))
		die("failed to read FIT header");

	if (fdt_get_totalsize(fit_hdr, &fit_hdr_size))
		die("invalid FIT FDT magic");

	if (fit_hdr_size < 64 || fit_hdr_size > FIT_HDR_MAX_SIZE)
		die("FIT header size out of range");

	if (ubi_read(0, fit_hdr_size, fit_hdr))
		die("failed to read full FIT header");

	if (fit_parse(fit_hdr, fit_hdr_size, &kinfo, &dinfo))
		die("failed to parse FIT images");

	u32 load_addr = kinfo.load_addr ? kinfo.load_addr : DEFAULT_KERNEL_LOAD;
	u32 entry_addr = kinfo.entry_addr ? kinfo.entry_addr : load_addr;

	if (dinfo.data_size > DTB_MAX_SIZE)
		die("DTB too large");

	uart_puts("Loading DTB (");
	uart_putdec(dinfo.data_size);
	uart_puts(" bytes) to ");
	uart_puthex(DTB_LOAD_ADDR);
	uart_putc('\n');

	if (ubi_read(dinfo.data_offset, dinfo.data_size, (u8 *)DTB_LOAD_ADDR))
		die("failed to read DTB from UBI");

	if (be32((u8 *)DTB_LOAD_ADDR) != FDT_MAGIC)
		die("loaded DTB has invalid magic");

	uart_puts("Loading kernel (");
	uart_putdec(kinfo.data_size);
	uart_puts(" bytes");
	uart_puts(kinfo.is_gzip ? ", gzip" : ", raw");
	uart_puts(")...\n");

	if (kinfo.is_gzip) {
		u32 out_len = 0;

		if (kinfo.data_size > COMP_MAX_SIZE)
			die("compressed kernel too large");
		if (ubi_read(kinfo.data_offset, kinfo.data_size, (u8 *)COMP_BUF_ADDR))
			die("failed to read compressed kernel from UBI");

		uart_puts("Decompressing kernel...\n");
		int err = gunzip((const u8 *)COMP_BUF_ADDR, kinfo.data_size,
				 (u8 *)load_addr, KERNEL_MAX_SIZE, &out_len);
		if (err) {
			uart_puts("gunzip error: ");
			uart_putdec((u32)(-err));
			uart_putc('\n');
			die("kernel decompression failed");
		}
		uart_puts("Decompressed ");
		uart_putdec(out_len);
		uart_puts(" bytes to ");
		uart_puthex(load_addr);
		uart_putc('\n');
	} else {
		if (kinfo.data_size > KERNEL_MAX_SIZE)
			die("raw kernel too large");
		if (ubi_read(kinfo.data_offset, kinfo.data_size, (u8 *)load_addr))
			die("failed to read kernel from UBI");
	}

	uart_puts("Booting Linux at ");
	uart_puthex(entry_addr);
	uart_puts(" with DTB at ");
	uart_puthex(DTB_LOAD_ADDR);
	uart_putc('\n');

	boot_linux(entry_addr, DTB_LOAD_ADDR);
}
