/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Minimal read-only UBI volume reader for 128 MiB SPI-NAND (2 KiB page, 128 KiB PEB).
 */
#include "ubi.h"
#include "snfi_nand.h"
#include "uart.h"

#define UBI_EC_HDR_MAGIC	0x55424923U	/* "UBI#" */
#define UBI_VID_HDR_MAGIC	0x55424921U	/* "UBI!" */
#define UBI_LAYOUT_VOL_ID	0x7fffefffU
#define UBI_VTBL_RECORD_SIZE	172U
#define UBI_MAX_VOLUMES		128U
#define UBI_MAX_PEBS		NAND_NUM_BLOCKS

struct peb_entry {
	u32 vol_id;
	u32 lnum;
	u64 sqnum;
	u16 peb;
	u16 data_offset;
};

static struct peb_entry scan_table[UBI_MAX_PEBS];
static u32 scan_count;

static u16 leb_to_peb[UBI_MAX_PEBS];
static u64 leb_sqnum[UBI_MAX_PEBS];
static u32 ubi_data_offset;
static u32 ubi_leb_size;
static u32 ubi_max_leb;

static int find_vol_id_in_vtbl(u32 vtbl_peb, u32 data_off, const char *vol_name,
			       u32 *out_vol_id)
{
	u8 rec[UBI_VTBL_RECORD_SIZE];
	size_t target_len = strlen(vol_name);

	for (u32 id = 0; id < UBI_MAX_VOLUMES; id++) {
		u32 off = data_off + id * UBI_VTBL_RECORD_SIZE;

		if (nand_read_bytes(vtbl_peb, off, UBI_VTBL_RECORD_SIZE, rec))
			return -1;

		u32 expected_crc = be32(rec + 168);
		if (crc32_ubi(rec, 168) != expected_crc)
			continue;

		u32 reserved_pebs = be32(rec + 0);
		if (reserved_pebs == 0)
			continue;

		u16 name_len = be16(rec + 14);
		if (name_len == target_len &&
		    memcmp(rec + 16, vol_name, target_len) == 0) {
			*out_vol_id = id;
			return 0;
		}
	}
	return -1;
}

int ubi_mount_volume(u32 start_addr, const char *vol_name)
{
	u32 first_peb = start_addr / NAND_BLOCK_SIZE;
	u32 vtbl_peb[2] = { 0xffffffffU, 0xffffffffU };
	u64 vtbl_sqnum[2] = { 0, 0 };
	u32 vtbl_data_off = 4096U;
	u8 hdr[64];

	scan_count = 0;
	ubi_data_offset = 0;
	ubi_leb_size = 0;
	ubi_max_leb = 0;

	uart_puts("UBI: scanning PEBs from ");
	uart_putdec(first_peb);
	uart_puts(" to ");
	uart_putdec(NAND_NUM_BLOCKS - 1);
	uart_putc('\n');

	for (u32 peb = first_peb; peb < NAND_NUM_BLOCKS; peb++) {
		if (nand_is_bad_block(peb))
			continue;

		if (nand_read_bytes(peb, 0, 64, hdr))
			continue;

		if (be32(hdr + 0) != UBI_EC_HDR_MAGIC || hdr[4] != 1)
			continue;
		if (crc32_ubi(hdr, 60) != be32(hdr + 60))
			continue;

		u32 vid_off = be32(hdr + 16);
		u32 data_off = be32(hdr + 20);
		if (vid_off >= NAND_BLOCK_SIZE || data_off >= NAND_BLOCK_SIZE)
			continue;

		if (nand_read_bytes(peb, vid_off, 64, hdr))
			continue;

		if (be32(hdr + 0) != UBI_VID_HDR_MAGIC || hdr[4] != 1)
			continue;
		if (crc32_ubi(hdr, 60) != be32(hdr + 60))
			continue;

		u32 vol_id = be32(hdr + 8);
		u32 lnum = be32(hdr + 12);
		u64 sqnum = be64(hdr + 40);

		if (vol_id == UBI_LAYOUT_VOL_ID && lnum < 2) {
			if (vtbl_peb[lnum] == 0xffffffffU || sqnum > vtbl_sqnum[lnum]) {
				vtbl_peb[lnum] = peb;
				vtbl_sqnum[lnum] = sqnum;
				vtbl_data_off = data_off;
			}
			continue;
		}

		if (scan_count < UBI_MAX_PEBS) {
			scan_table[scan_count].vol_id = vol_id;
			scan_table[scan_count].lnum = lnum;
			scan_table[scan_count].sqnum = sqnum;
			scan_table[scan_count].peb = (u16)peb;
			scan_table[scan_count].data_offset = (u16)data_off;
			scan_count++;
		}
	}

	u32 target_vol_id = 0xffffffffU;
	for (int copy = 0; copy < 2; copy++) {
		if (vtbl_peb[copy] != 0xffffffffU &&
		    find_vol_id_in_vtbl(vtbl_peb[copy], vtbl_data_off, vol_name,
					&target_vol_id) == 0)
			break;
	}

	if (target_vol_id == 0xffffffffU) {
		uart_puts("UBI: volume not found: ");
		uart_puts(vol_name);
		uart_putc('\n');
		return -1;
	}

	for (u32 i = 0; i < UBI_MAX_PEBS; i++) {
		leb_to_peb[i] = 0xffffU;
		leb_sqnum[i] = 0;
	}

	u32 mapped = 0;
	for (u32 i = 0; i < scan_count; i++) {
		if (scan_table[i].vol_id != target_vol_id)
			continue;

		u32 lnum = scan_table[i].lnum;
		if (lnum >= UBI_MAX_PEBS)
			continue;

		if (leb_to_peb[lnum] == 0xffffU || scan_table[i].sqnum > leb_sqnum[lnum]) {
			if (leb_to_peb[lnum] == 0xffffU)
				mapped++;
			leb_to_peb[lnum] = scan_table[i].peb;
			leb_sqnum[lnum] = scan_table[i].sqnum;
			ubi_data_offset = scan_table[i].data_offset;
			if (lnum + 1 > ubi_max_leb)
				ubi_max_leb = lnum + 1;
		}
	}

	if (mapped == 0 || ubi_data_offset == 0) {
		uart_puts("UBI: volume is empty\n");
		return -1;
	}

	ubi_leb_size = NAND_BLOCK_SIZE - ubi_data_offset;

	uart_puts("UBI: mounted '");
	uart_puts(vol_name);
	uart_puts("' vol_id=");
	uart_putdec(target_vol_id);
	uart_puts(" lebs=");
	uart_putdec(mapped);
	uart_puts(" leb_size=");
	uart_putdec(ubi_leb_size);
	uart_putc('\n');

	return 0;
}

int ubi_read(u32 offset, u32 len, u8 *dst)
{
	while (len > 0) {
		u32 lnum = offset / ubi_leb_size;
		u32 off_in_leb = offset % ubi_leb_size;
		u32 chunk = ubi_leb_size - off_in_leb;

		if (chunk > len)
			chunk = len;

		if (lnum >= ubi_max_leb || leb_to_peb[lnum] == 0xffffU) {
			/* Unmapped LEB reads as 0xff */
			memset(dst, 0xff, chunk);
		} else {
			if (nand_read_bytes(leb_to_peb[lnum],
					    ubi_data_offset + off_in_leb,
					    chunk, dst))
				return -1;
		}

		dst += chunk;
		offset += chunk;
		len -= chunk;
	}
	return 0;
}
