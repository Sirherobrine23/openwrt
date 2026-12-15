/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _TYPES_H
#define _TYPES_H

typedef unsigned char		u8;
typedef unsigned short		u16;
typedef unsigned int		u32;
typedef unsigned long long	u64;
typedef signed int		s32;
typedef __SIZE_TYPE__		size_t;

#ifndef NULL
#define NULL ((void *)0)
#endif

#define BIT(n)			(1U << (n))

static inline u32 readl(u32 addr)
{
	return *(volatile u32 *)(__UINTPTR_TYPE__)addr;
}

static inline void writel(u32 val, u32 addr)
{
	*(volatile u32 *)(__UINTPTR_TYPE__)addr = val;
}

static inline u16 be16(const void *p)
{
	const u8 *b = (const u8 *)p;
	return ((u16)b[0] << 8) | b[1];
}

static inline u32 be32(const void *p)
{
	const u8 *b = (const u8 *)p;
	return ((u32)b[0] << 24) | ((u32)b[1] << 16) |
	       ((u32)b[2] << 8)  | b[3];
}

static inline u64 be64(const void *p)
{
	const u8 *b = (const u8 *)p;
	return ((u64)be32(b) << 32) | be32(b + 4);
}

void *memcpy(void *dst, const void *src, size_t n);
void *memset(void *dst, int c, size_t n);
int memcmp(const void *a, const void *b, size_t n);
int strcmp(const char *a, const char *b);
size_t strlen(const char *s);
u32 crc32_ieee(u32 crc, const u8 *buf, size_t len);
u32 crc32_ubi(const void *buf, size_t len);

#endif
