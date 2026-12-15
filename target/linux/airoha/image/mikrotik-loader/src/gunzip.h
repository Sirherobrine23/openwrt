/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _GUNZIP_H
#define _GUNZIP_H

#include "types.h"

int gunzip(const u8 *src, u32 src_len, u8 *dst, u32 dst_max, u32 *out_len);

#endif
