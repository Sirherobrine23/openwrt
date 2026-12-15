/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _UBI_H
#define _UBI_H

#include "types.h"

int ubi_mount_volume(u32 start_addr, const char *vol_name);
int ubi_read(u32 offset, u32 len, u8 *dst);

#endif
