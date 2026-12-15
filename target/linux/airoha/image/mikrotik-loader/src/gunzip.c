/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Minimal RFC 1952 gzip + RFC 1951 DEFLATE decompressor (freestanding).
 */
#include "gunzip.h"

#define MAXBITS		15
#define FASTBITS	9
#define FASTSIZE	(1U << FASTBITS)
#define MAXLCODES	286
#define MAXDCODES	30
#define MAXCODES	(MAXLCODES + MAXDCODES)
#define FIXLCODES	288

struct bitreader {
	const u8 *in;
	u32 in_len;
	u32 in_pos;
	u32 bitbuf;
	int bitcnt;
	u8 *out;
	u32 out_max;
	u32 out_pos;
};

struct huffman {
	u16 count[MAXBITS + 1];
	u16 symbol[MAXLCODES];
	/* Fast lookup for codes <= FASTBITS: bits [3:0] = bitlen (0=slow), [15:4] = symbol */
	u16 fast[FASTSIZE];
};

static int bits(struct bitreader *br, int need)
{
	u32 val = br->bitbuf;

	while (br->bitcnt < need) {
		if (br->in_pos >= br->in_len)
			return -1;
		val |= (u32)br->in[br->in_pos++] << br->bitcnt;
		br->bitcnt += 8;
	}
	br->bitbuf = val >> need;
	br->bitcnt -= need;
	return (int)(val & ((1U << need) - 1U));
}

static int huff_construct(struct huffman *h, const u8 *length, int n)
{
	u16 offs[MAXBITS + 1];
	int left;

	for (int len = 0; len <= MAXBITS; len++)
		h->count[len] = 0;
	for (int sym = 0; sym < n; sym++)
		h->count[length[sym]]++;
	if (h->count[0] == n)
		return 0;

	left = 1;
	for (int len = 1; len <= MAXBITS; len++) {
		left <<= 1;
		left -= h->count[len];
		if (left < 0)
			return -1;
	}

	offs[1] = 0;
	for (int len = 1; len < MAXBITS; len++)
		offs[len + 1] = offs[len] + h->count[len];

	for (int sym = 0; sym < n; sym++) {
		if (length[sym] != 0)
			h->symbol[offs[length[sym]]++] = (u16)sym;
	}

	/* Build fast lookup table for codes <= FASTBITS (LSB-first bit order) */
	memset(h->fast, 0, sizeof(h->fast));
	int code = 0;
	int idx = 0;
	for (int len = 1; len <= FASTBITS; len++) {
		int cnt = h->count[len];
		for (int i = 0; i < cnt; i++) {
			u16 sym = h->symbol[idx++];
			/* Reverse `len` bits of `code` */
			u32 rev = 0;
			for (int b = 0; b < len; b++)
				rev = (rev << 1) | ((code >> b) & 1U);
			u16 entry = (u16)((sym << 4) | (u16)len);
			u32 step = 1U << len;
			for (u32 fill = rev; fill < FASTSIZE; fill += step)
				h->fast[fill] = entry;
			code++;
		}
		code <<= 1;
	}
	return left ? 1 : 0;
}

static inline int huff_decode(struct bitreader *br, const struct huffman *h)
{
	while (br->bitcnt < FASTBITS && br->in_pos < br->in_len) {
		br->bitbuf |= (u32)br->in[br->in_pos++] << br->bitcnt;
		br->bitcnt += 8;
	}

	if (br->bitcnt >= FASTBITS) {
		u16 entry = h->fast[br->bitbuf & (FASTSIZE - 1U)];
		if (entry) {
			int len = entry & 0xf;
			br->bitbuf >>= len;
			br->bitcnt -= len;
			return entry >> 4;
		}
	}

	int code = 0;
	int first = 0;
	int index = 0;

	for (int len = 1; len <= MAXBITS; len++) {
		int b = bits(br, 1);
		if (b < 0)
			return -1;
		code |= b;
		int count = h->count[len];
		if (code - count < first)
			return h->symbol[index + (code - first)];
		index += count;
		first = (first + count) << 1;
		code <<= 1;
	}
	return -1;
}

static int inflate_stored(struct bitreader *br)
{
	/* Discard partial byte */
	br->bitbuf = 0;
	br->bitcnt = 0;

	if (br->in_pos + 4 > br->in_len)
		return -1;
	u16 len = (u16)(br->in[br->in_pos] | (br->in[br->in_pos + 1] << 8));
	u16 nlen = (u16)(br->in[br->in_pos + 2] | (br->in[br->in_pos + 3] << 8));
	br->in_pos += 4;

	if ((u16)(len ^ nlen) != 0xffffU)
		return -1;
	if (br->in_pos + len > br->in_len || br->out_pos + len > br->out_max)
		return -1;

	memcpy(br->out + br->out_pos, br->in + br->in_pos, len);
	br->in_pos += len;
	br->out_pos += len;
	return 0;
}

static int inflate_codes(struct bitreader *br,
			 const struct huffman *lencode,
			 const struct huffman *distcode)
{
	static const u16 lens[29] = {
		3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
		35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
	};
	static const u8 lext[29] = {
		0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
		3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
	};
	static const u16 dists[30] = {
		1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
		257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
		8193, 12289, 16385, 24577
	};
	static const u8 dext[30] = {
		0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
		7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
	};

	for (;;) {
		int sym = huff_decode(br, lencode);
		if (sym < 0)
			return -1;
		if (sym < 256) {
			if (br->out_pos >= br->out_max)
				return -1;
			br->out[br->out_pos++] = (u8)sym;
		} else if (sym == 256) {
			return 0;
		} else {
			sym -= 257;
			if (sym >= 29)
				return -1;
			int extra = bits(br, lext[sym]);
			if (extra < 0)
				return -1;
			u32 len = lens[sym] + (u32)extra;

			int dsym = huff_decode(br, distcode);
			if (dsym < 0 || dsym >= 30)
				return -1;
			extra = bits(br, dext[dsym]);
			if (extra < 0)
				return -1;
			u32 dist = dists[dsym] + (u32)extra;

			if (dist > br->out_pos || br->out_pos + len > br->out_max)
				return -1;
			while (len--) {
				br->out[br->out_pos] = br->out[br->out_pos - dist];
				br->out_pos++;
			}
		}
	}
}

static struct huffman lencode_tbl;
static struct huffman distcode_tbl;

static int inflate_fixed(struct bitreader *br)
{
	u8 lengths[FIXLCODES];
	int sym;

	for (sym = 0; sym < 144; sym++)
		lengths[sym] = 8;
	for (; sym < 256; sym++)
		lengths[sym] = 9;
	for (; sym < 280; sym++)
		lengths[sym] = 7;
	for (; sym < FIXLCODES; sym++)
		lengths[sym] = 8;
	huff_construct(&lencode_tbl, lengths, FIXLCODES);

	for (sym = 0; sym < MAXDCODES; sym++)
		lengths[sym] = 5;
	huff_construct(&distcode_tbl, lengths, MAXDCODES);

	return inflate_codes(br, &lencode_tbl, &distcode_tbl);
}

static int inflate_dynamic(struct bitreader *br)
{
	static const u8 order[19] = {
		16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
	};
	u8 lengths[MAXCODES];

	int nlen = bits(br, 5);
	int ndist = bits(br, 5);
	int ncode = bits(br, 4);
	if (nlen < 0 || ndist < 0 || ncode < 0)
		return -1;
	nlen += 257;
	ndist += 1;
	ncode += 4;
	if (nlen > MAXLCODES || ndist > MAXDCODES)
		return -1;

	memset(lengths, 0, 19);
	for (int i = 0; i < ncode; i++) {
		int b = bits(br, 3);
		if (b < 0)
			return -1;
		lengths[order[i]] = (u8)b;
	}

	if (huff_construct(&lencode_tbl, lengths, 19) < 0)
		return -1;

	int idx = 0;
	while (idx < nlen + ndist) {
		int sym = huff_decode(br, &lencode_tbl);
		if (sym < 0)
			return -1;
		if (sym < 16) {
			lengths[idx++] = (u8)sym;
		} else {
			u8 val = 0;
			int rep;
			if (sym == 16) {
				if (idx == 0)
					return -1;
				val = lengths[idx - 1];
				rep = bits(br, 2);
				if (rep < 0)
					return -1;
				rep += 3;
			} else if (sym == 17) {
				rep = bits(br, 3);
				if (rep < 0)
					return -1;
				rep += 3;
			} else {
				rep = bits(br, 7);
				if (rep < 0)
					return -1;
				rep += 11;
			}
			if (idx + rep > nlen + ndist)
				return -1;
			while (rep--)
				lengths[idx++] = val;
		}
	}

	if (lengths[256] == 0)
		return -1;
	if (huff_construct(&lencode_tbl, lengths, nlen) < 0)
		return -1;
	if (huff_construct(&distcode_tbl, lengths + nlen, ndist) < 0)
		return -1;

	return inflate_codes(br, &lencode_tbl, &distcode_tbl);
}

int gunzip(const u8 *src, u32 src_len, u8 *dst, u32 dst_max, u32 *out_len)
{
	if (src_len < 18)
		return -1;
	if (src[0] != 0x1f || src[1] != 0x8b || src[2] != 8)
		return -1;

	u8 flg = src[3];
	u32 pos = 10;

	if (flg & 0x04) { /* FEXTRA */
		if (pos + 2 > src_len)
			return -1;
		u16 xlen = (u16)(src[pos] | (src[pos + 1] << 8));
		pos += 2 + xlen;
	}
	if (flg & 0x08) { /* FNAME */
		while (pos < src_len && src[pos] != 0)
			pos++;
		pos++;
	}
	if (flg & 0x10) { /* FCOMMENT */
		while (pos < src_len && src[pos] != 0)
			pos++;
		pos++;
	}
	if (flg & 0x02) /* FHCRC */
		pos += 2;

	if (pos + 8 > src_len)
		return -1;

	struct bitreader br;
	br.in = src + pos;
	br.in_len = src_len - pos - 8;
	br.in_pos = 0;
	br.bitbuf = 0;
	br.bitcnt = 0;
	br.out = dst;
	br.out_max = dst_max;
	br.out_pos = 0;

	int last = 0;
	while (!last) {
		last = bits(&br, 1);
		int type = bits(&br, 2);
		if (last < 0 || type < 0)
			return -1;

		int err;
		if (type == 0)
			err = inflate_stored(&br);
		else if (type == 1)
			err = inflate_fixed(&br);
		else if (type == 2)
			err = inflate_dynamic(&br);
		else
			return -1;

		if (err)
			return -1;
	}

	/* Verify gzip trailer CRC32 and ISIZE (little-endian) */
	const u8 *tr = src + src_len - 8;
	u32 exp_crc = (u32)tr[0] | ((u32)tr[1] << 8) |
		      ((u32)tr[2] << 16) | ((u32)tr[3] << 24);
	u32 exp_isize = (u32)tr[4] | ((u32)tr[5] << 8) |
			((u32)tr[6] << 16) | ((u32)tr[7] << 24);

	if (crc32_ieee(0, dst, br.out_pos) != exp_crc)
		return -2;
	if ((br.out_pos & 0xffffffffU) != exp_isize)
		return -3;

	*out_len = br.out_pos;
	return 0;
}
