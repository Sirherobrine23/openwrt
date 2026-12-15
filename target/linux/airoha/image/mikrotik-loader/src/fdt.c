/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Minimal read-only Flattened Device Tree (FDT) / FIT image parser.
 * Supports inline `data`, external `data-position`, and external `data-offset`.
 */
#include "fdt.h"
#include "uart.h"

#define FDT_BEGIN_NODE	0x00000001U
#define FDT_END_NODE	0x00000002U
#define FDT_PROP	0x00000003U
#define FDT_NOP		0x00000004U
#define FDT_END		0x00000009U

static inline u32 align4(u32 v)
{
	return (v + 3U) & ~3U;
}

int fdt_get_totalsize(const u8 *fdt, u32 *totalsize)
{
	if (be32(fdt + 0) != FDT_MAGIC)
		return -1;
	*totalsize = be32(fdt + 4);
	return 0;
}

/*
 * Walk the FDT structure block and extract /configurations (default or first)
 * to find kernel & fdt image names, then extract their metadata from /images/.
 */
static int find_default_config(const u8 *fdt, u32 off_struct, u32 off_strings,
			       u32 size_struct, char *kernel_name,
			       char *fdt_name, size_t name_max)
{
	u32 pos = 0;
	int depth = 0;
	int in_configs = 0;
	char default_cfg[64];
	char cur_cfg[64];
	char first_kernel[64];
	char first_fdt[64];
	char cur_kernel[64];
	char cur_fdt[64];
	int have_first = 0;

	default_cfg[0] = '\0';
	cur_cfg[0] = '\0';
	first_kernel[0] = '\0';
	first_fdt[0] = '\0';
	cur_kernel[0] = '\0';
	cur_fdt[0] = '\0';
	kernel_name[0] = '\0';
	fdt_name[0] = '\0';

	while (pos + 4 <= size_struct) {
		u32 tok = be32(fdt + off_struct + pos);
		pos += 4;

		if (tok == FDT_BEGIN_NODE) {
			const char *name = (const char *)(fdt + off_struct + pos);
			size_t nlen = strlen(name);
			pos += align4((u32)nlen + 1);

			if (depth == 1 && strcmp(name, "configurations") == 0) {
				in_configs = 1;
			} else if (depth == 2 && in_configs) {
				size_t clen = nlen < sizeof(cur_cfg) - 1 ? nlen : sizeof(cur_cfg) - 1;
				memcpy(cur_cfg, name, clen);
				cur_cfg[clen] = '\0';
				cur_kernel[0] = '\0';
				cur_fdt[0] = '\0';
			}
			depth++;
		} else if (tok == FDT_END_NODE) {
			depth--;
			if (depth == 2 && in_configs) {
				if (cur_kernel[0] && cur_fdt[0]) {
					if (!have_first) {
						memcpy(first_kernel, cur_kernel, sizeof(first_kernel));
						memcpy(first_fdt, cur_fdt, sizeof(first_fdt));
						have_first = 1;
					}
					if (default_cfg[0] && strcmp(cur_cfg, default_cfg) == 0) {
						size_t kl = strlen(cur_kernel);
						size_t fl = strlen(cur_fdt);
						if (kl < name_max && fl < name_max) {
							memcpy(kernel_name, cur_kernel, kl + 1);
							memcpy(fdt_name, cur_fdt, fl + 1);
							return 0;
						}
					}
				}
			} else if (depth == 1 && in_configs) {
				in_configs = 0;
			}
		} else if (tok == FDT_PROP) {
			if (pos + 8 > size_struct)
				return -1;
			u32 plen = be32(fdt + off_struct + pos);
			u32 nameoff = be32(fdt + off_struct + pos + 4);
			pos += 8;
			const char *pname = (const char *)(fdt + off_strings + nameoff);
			const char *pval = (const char *)(fdt + off_struct + pos);
			pos += align4(plen);

			if (in_configs && depth == 2 && strcmp(pname, "default") == 0 && plen > 0) {
				size_t l = plen - 1 < sizeof(default_cfg) - 1 ? plen - 1 : sizeof(default_cfg) - 1;
				memcpy(default_cfg, pval, l);
				default_cfg[l] = '\0';
			} else if (in_configs && depth == 3 && plen > 0) {
				if (strcmp(pname, "kernel") == 0) {
					size_t l = strlen(pval);
					if (l >= sizeof(cur_kernel))
						l = sizeof(cur_kernel) - 1;
					memcpy(cur_kernel, pval, l);
					cur_kernel[l] = '\0';
				} else if (strcmp(pname, "fdt") == 0) {
					size_t l = strlen(pval);
					if (l >= sizeof(cur_fdt))
						l = sizeof(cur_fdt) - 1;
					memcpy(cur_fdt, pval, l);
					cur_fdt[l] = '\0';
				}
			}
		} else if (tok == FDT_NOP) {
			continue;
		} else if (tok == FDT_END) {
			break;
		} else {
			return -1;
		}
	}

	if (have_first) {
		size_t kl = strlen(first_kernel);
		size_t fl = strlen(first_fdt);
		if (kl < name_max && fl < name_max) {
			memcpy(kernel_name, first_kernel, kl + 1);
			memcpy(fdt_name, first_fdt, fl + 1);
			return 0;
		}
	}
	return -1;
}

static void parse_image_prop(const char *pname, const u8 *pval, u32 plen,
			     u32 prop_file_off, u32 fdt_totalsize,
			     struct fit_image_info *info)
{
	if (strcmp(pname, "data-position") == 0 && plen >= 4) {
		info->data_offset = be32(pval);
		info->valid = 1;
	} else if (strcmp(pname, "data-offset") == 0 && plen >= 4) {
		info->data_offset = align4(fdt_totalsize) + be32(pval);
		info->valid = 1;
	} else if (strcmp(pname, "data-size") == 0 && plen >= 4) {
		info->data_size = be32(pval);
	} else if (strcmp(pname, "data") == 0 && plen > 0) {
		info->data_offset = prop_file_off;
		info->data_size = plen;
		info->valid = 1;
	} else if (strcmp(pname, "load") == 0 && plen >= 4) {
		info->load_addr = be32(pval);
	} else if (strcmp(pname, "entry") == 0 && plen >= 4) {
		info->entry_addr = be32(pval);
	} else if (strcmp(pname, "compression") == 0 && plen > 0) {
		if (strcmp((const char *)pval, "gzip") == 0)
			info->is_gzip = 1;
	}
}

int fit_parse(const u8 *fdt, u32 fdt_size,
	      struct fit_image_info *kernel,
	      struct fit_image_info *dtb)
{
	u32 totalsize = be32(fdt + 4);
	u32 off_struct = be32(fdt + 8);
	u32 off_strings = be32(fdt + 12);
	u32 size_struct = be32(fdt + 36);
	char kernel_name[64];
	char fdt_name[64];

	if (be32(fdt + 0) != FDT_MAGIC || totalsize > fdt_size)
		return -1;

	memset(kernel, 0, sizeof(*kernel));
	memset(dtb, 0, sizeof(*dtb));

	if (find_default_config(fdt, off_struct, off_strings, size_struct,
				kernel_name, fdt_name, sizeof(kernel_name))) {
		/* Fallback to OpenWrt default names */
		memcpy(kernel_name, "kernel-1", 9);
		memcpy(fdt_name, "fdt-1", 6);
	}

	uart_puts("FIT: kernel=");
	uart_puts(kernel_name);
	uart_puts(" fdt=");
	uart_puts(fdt_name);
	uart_putc('\n');

	u32 pos = 0;
	int depth = 0;
	int in_images = 0;
	struct fit_image_info *cur = NULL;

	while (pos + 4 <= size_struct) {
		u32 tok = be32(fdt + off_struct + pos);
		pos += 4;

		if (tok == FDT_BEGIN_NODE) {
			const char *name = (const char *)(fdt + off_struct + pos);
			pos += align4((u32)strlen(name) + 1);

			if (depth == 1 && strcmp(name, "images") == 0) {
				in_images = 1;
			} else if (depth == 2 && in_images) {
				if (strcmp(name, kernel_name) == 0)
					cur = kernel;
				else if (strcmp(name, fdt_name) == 0)
					cur = dtb;
				else
					cur = NULL;
			}
			depth++;
		} else if (tok == FDT_END_NODE) {
			depth--;
			if (depth == 2)
				cur = NULL;
			else if (depth == 1)
				in_images = 0;
		} else if (tok == FDT_PROP) {
			if (pos + 8 > size_struct)
				return -1;
			u32 plen = be32(fdt + off_struct + pos);
			u32 nameoff = be32(fdt + off_struct + pos + 4);
			pos += 8;
			u32 prop_file_off = off_struct + pos;
			const char *pname = (const char *)(fdt + off_strings + nameoff);
			const u8 *pval = fdt + prop_file_off;
			pos += align4(plen);

			if (cur && depth == 3)
				parse_image_prop(pname, pval, plen, prop_file_off,
						 totalsize, cur);
		} else if (tok == FDT_NOP) {
			continue;
		} else if (tok == FDT_END) {
			break;
		} else {
			return -1;
		}
	}

	if (!kernel->valid || kernel->data_size == 0 ||
	    !dtb->valid || dtb->data_size == 0)
		return -1;

	return 0;
}
