/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _FDT_H
#define _FDT_H

#include "types.h"

#define FDT_MAGIC	0xd00dfeedU

struct fit_image_info {
	u32 data_offset;	/* offset from start of FIT image (or inline offset) */
	u32 data_size;
	u32 load_addr;
	u32 entry_addr;
	int is_gzip;
	int valid;
};

int fdt_get_totalsize(const u8 *fdt, u32 *totalsize);
int fit_parse(const u8 *fdt, u32 fdt_size,
	      struct fit_image_info *kernel,
	      struct fit_image_info *dtb);

#endif
