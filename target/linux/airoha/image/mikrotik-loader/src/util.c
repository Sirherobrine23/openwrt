/* SPDX-License-Identifier: GPL-2.0-only */
#include "types.h"

void *memcpy(void *dst, const void *src, size_t n)
{
	u8 *d = (u8 *)dst;
	const u8 *s = (const u8 *)src;

	while (n--)
		*d++ = *s++;
	return dst;
}

void *memset(void *dst, int c, size_t n)
{
	u8 *d = (u8 *)dst;

	while (n--)
		*d++ = (u8)c;
	return dst;
}

int memcmp(const void *a, const void *b, size_t n)
{
	const u8 *pa = (const u8 *)a;
	const u8 *pb = (const u8 *)b;

	while (n--) {
		if (*pa != *pb)
			return (int)*pa - (int)*pb;
		pa++;
		pb++;
	}
	return 0;
}

int strcmp(const char *a, const char *b)
{
	while (*a && (*a == *b)) {
		a++;
		b++;
	}
	return (int)(u8)*a - (int)(u8)*b;
}

size_t strlen(const char *s)
{
	size_t n = 0;

	while (*s++)
		n++;
	return n;
}

static u32 crc32_tbl[256];
static int crc32_inited;

static void crc32_init(void)
{
	if (crc32_inited)
		return;
	for (u32 i = 0; i < 256; i++) {
		u32 c = i;
		for (int j = 0; j < 8; j++)
			c = (c >> 1) ^ (0xedb88320U & -(c & 1U));
		crc32_tbl[i] = c;
	}
	crc32_inited = 1;
}

/* Standard IEEE 802.3 CRC32 (reversed poly 0xedb88320). */
u32 crc32_ieee(u32 crc, const u8 *buf, size_t len)
{
	crc32_init();
	crc = ~crc;
	while (len--)
		crc = (crc >> 8) ^ crc32_tbl[(crc ^ *buf++) & 0xffU];
	return ~crc;
}

/* UBI CRC32 uses initial value 0xffffffff and no final XOR. */
u32 crc32_ubi(const void *buf, size_t len)
{
	const u8 *p = (const u8 *)buf;
	u32 crc = 0xffffffffU;

	crc32_init();
	while (len--)
		crc = (crc >> 8) ^ crc32_tbl[(crc ^ *p++) & 0xffU];
	return crc;
}
