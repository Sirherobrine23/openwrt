/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _SNFI_NAND_H
#define _SNFI_NAND_H

#include "types.h"

#define NAND_PAGE_SIZE		2048U
#define NAND_PAGES_PER_BLOCK	64U
#define NAND_BLOCK_SIZE		(NAND_PAGE_SIZE * NAND_PAGES_PER_BLOCK) /* 128 KiB */
#define NAND_TOTAL_SIZE		(128U * 1024U * 1024U)                  /* 128 MiB */
#define NAND_NUM_BLOCKS		(NAND_TOTAL_SIZE / NAND_BLOCK_SIZE)     /* 1024 */

int nand_init(void);
int nand_is_bad_block(u32 peb);
int nand_read_bytes(u32 peb, u32 offset, u32 len, u8 *dst);

#endif
