/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Minimal EN7523 SPI-NAND reader using manual SFC mode + GPIO1 CS1 mux
 * (MikroTik E50UG / E60iUGS / E62iUGS-2axD5axT).
 */
#include "snfi_nand.h"
#include "uart.h"

#define SFC_BASE		0x1fa10000U
#define SF_READ_IDLE_EN		(SFC_BASE + 0x004)
#define SF_MTX_MODE_TOG		(SFC_BASE + 0x014)
#define SF_RDCTL_FSM		(SFC_BASE + 0x018)
#define SF_MACMUX_SEL		(SFC_BASE + 0x01c)
#define SF_MANUAL_EN		(SFC_BASE + 0x020)
#define SF_OPFIFO_EMPTY		(SFC_BASE + 0x024)
#define SF_OPFIFO_WDATA		(SFC_BASE + 0x028)
#define SF_OPFIFO_FULL		(SFC_BASE + 0x02c)
#define SF_OPFIFO_WR		(SFC_BASE + 0x030)
#define SF_DFIFO_FULL		(SFC_BASE + 0x034)
#define SF_DFIFO_WDATA		(SFC_BASE + 0x038)
#define SF_DFIFO_EMPTY		(SFC_BASE + 0x03c)
#define SF_DFIFO_RD		(SFC_BASE + 0x040)
#define SF_DFIFO_RDATA		(SFC_BASE + 0x044)
#define SF_SLAVE_SEL		(SFC_BASE + 0x0e4)
#define SF_NFI2SPI_EN		(SFC_BASE + 0x130)

#define GPIO_BASE		0x1fbf0200U
#define REG_GPIO_CTRL		(GPIO_BASE + 0x00)
#define REG_GPIO_DATA		(GPIO_BASE + 0x04)
#define REG_GPIO_OE		(GPIO_BASE + 0x14)

#define OP_CSH			0x00U
#define OP_CSL			0x01U
#define OP_CK			0x02U
#define OP_OUTS			0x08U
#define OP_INS			0x0cU

#define OP_SHIFT		9
#define SPIN_LIMIT		1000000U

/* Standard SPI-NAND commands */
#define SPINAND_CMD_GET_FEATURE	0x0fU
#define SPINAND_CMD_PAGE_READ	0x13U
#define SPINAND_CMD_READ_CACHE	0x03U
#define SPINAND_CMD_READ_ID	0x9fU

#define SPINAND_REG_STATUS	0xc0U
#define SPINAND_STATUS_OIP	BIT(0)
#define SPINAND_STATUS_ECC_MASK	(3U << 4)
#define SPINAND_STATUS_ECC_UNCORR (2U << 4)

static u32 cached_page = 0xffffffffU;

static int wait_eq(u32 reg, u32 mask, u32 val)
{
	for (u32 i = 0; i < SPIN_LIMIT; i++) {
		if ((readl(reg) & mask) == val)
			return 0;
	}
	return -1;
}

static int sfc_op(u32 op, u32 len)
{
	u32 wdata = ((op & 0x1fU) << OP_SHIFT) | (len & 0x1ffU);

	if (wait_eq(SF_OPFIFO_FULL, 1, 0))
		return -1;
	writel(wdata, SF_OPFIFO_WDATA);
	writel(1, SF_OPFIFO_WR);
	return wait_eq(SF_OPFIFO_EMPTY, 1, 1);
}

static int sfc_manual_begin(void)
{
	/* Disable NFI2SPI DMA path and select native CS0 (external mux does CS1) */
	writel(readl(SF_NFI2SPI_EN) & ~1U, SF_NFI2SPI_EN);
	writel(readl(SF_SLAVE_SEL) & ~0x3U, SF_SLAVE_SEL);

	/* Switch to manual mode */
	writel(readl(SF_READ_IDLE_EN) & ~1U, SF_READ_IDLE_EN);
	if (wait_eq(SF_RDCTL_FSM, 0xf, 0))
		return -1;
	writel(0x9, SF_MTX_MODE_TOG);
	writel(1, SF_MANUAL_EN);
	writel(readl(SF_MACMUX_SEL) | 1U, SF_MACMUX_SEL);

	/* Ensure CS is high before starting */
	return sfc_op(OP_CSH, 1);
}

static int sfc_tx(const u8 *buf, u32 len)
{
	while (len > 0) {
		u32 chunk = len > 256 ? 256 : len;

		if (sfc_op(OP_OUTS, chunk))
			return -1;
		for (u32 i = 0; i < chunk; i++) {
			if (wait_eq(SF_DFIFO_FULL, 1, 0))
				return -1;
			writel(buf[i], SF_DFIFO_WDATA);
		}
		if (wait_eq(SF_OPFIFO_EMPTY, 1, 1))
			return -1;
		buf += chunk;
		len -= chunk;
	}
	return 0;
}

static int sfc_rx(u8 *buf, u32 len)
{
	while (len > 0) {
		u32 chunk = len > 256 ? 256 : len;

		if (sfc_op(OP_INS, chunk))
			return -1;
		for (u32 i = 0; i < chunk; i++) {
			if (wait_eq(SF_DFIFO_EMPTY, 1, 0))
				return -1;
			buf[i] = (u8)(readl(SF_DFIFO_RDATA) & 0xffU);
			writel(1, SF_DFIFO_RD);
		}
		if (wait_eq(SF_OPFIFO_EMPTY, 1, 1))
			return -1;
		buf += chunk;
		len -= chunk;
	}
	return 0;
}

static int spi_xfer(const u8 *tx, u32 tx_len, u8 *rx, u32 rx_len)
{
	int err = 0;

	if (sfc_op(OP_CSL, 1))
		return -1;
	if (tx_len && sfc_tx(tx, tx_len))
		err = -1;
	if (!err && rx_len && sfc_rx(rx, rx_len))
		err = -1;
	if (sfc_op(OP_CSH, 1))
		err = -1;
	return err;
}

static int spinand_get_feature(u8 reg, u8 *val)
{
	u8 cmd[2] = { SPINAND_CMD_GET_FEATURE, reg };

	return spi_xfer(cmd, sizeof(cmd), val, 1);
}

static int spinand_load_page(u32 page)
{
	u8 cmd[4];
	u8 st = 0;

	if (cached_page == page)
		return 0;

	cmd[0] = SPINAND_CMD_PAGE_READ;
	cmd[1] = (u8)((page >> 16) & 0xffU);
	cmd[2] = (u8)((page >> 8) & 0xffU);
	cmd[3] = (u8)(page & 0xffU);

	if (spi_xfer(cmd, sizeof(cmd), NULL, 0))
		return -1;

	for (u32 i = 0; i < SPIN_LIMIT; i++) {
		if (spinand_get_feature(SPINAND_REG_STATUS, &st))
			return -1;
		if (!(st & SPINAND_STATUS_OIP)) {
			if ((st & SPINAND_STATUS_ECC_MASK) == SPINAND_STATUS_ECC_UNCORR)
				return -2;
			cached_page = page;
			return 0;
		}
	}
	return -1;
}

static int spinand_read_cache(u16 col, u8 *dst, u32 len)
{
	u8 cmd[4];

	cmd[0] = SPINAND_CMD_READ_CACHE;
	cmd[1] = (u8)((col >> 8) & 0xffU);
	cmd[2] = (u8)(col & 0xffU);
	cmd[3] = 0x00; /* dummy byte */

	return spi_xfer(cmd, sizeof(cmd), dst, len);
}

static void select_cs1_nand_mux(void)
{
	u32 val;

	/* GPIO 1: output enable, CTRL bits [3:2] = 0b01 (output), DATA bit 1 = 0 (CS1) */
	val = readl(REG_GPIO_OE);
	writel(val | BIT(1), REG_GPIO_OE);

	val = readl(REG_GPIO_CTRL);
	val = (val & ~(3U << 2)) | (1U << 2);
	writel(val, REG_GPIO_CTRL);

	val = readl(REG_GPIO_DATA);
	writel(val & ~BIT(1), REG_GPIO_DATA);
}

int nand_init(void)
{
	u8 cmd[2] = { SPINAND_CMD_READ_ID, 0x00 };
	u8 id[3] = { 0, 0, 0 };

	select_cs1_nand_mux();
	if (sfc_manual_begin())
		return -1;

	cached_page = 0xffffffffU;

	if (spi_xfer(cmd, sizeof(cmd), id, sizeof(id)))
		return -1;

	uart_puts("SPI-NAND ID: ");
	uart_puthex(((u32)id[0] << 16) | ((u32)id[1] << 8) | id[2]);
	uart_putc('\n');

	if (id[0] == 0x00 || id[0] == 0xff)
		return -1;
	return 0;
}

int nand_is_bad_block(u32 peb)
{
	u8 bbm = 0xff;
	u32 page = peb * NAND_PAGES_PER_BLOCK;

	/* Load page 0 of the block (ignore ECC status when checking factory BBM) */
	u8 cmd[4] = {
		SPINAND_CMD_PAGE_READ,
		(u8)((page >> 16) & 0xffU),
		(u8)((page >> 8) & 0xffU),
		(u8)(page & 0xffU),
	};
	u8 st = 0;

	if (spi_xfer(cmd, sizeof(cmd), NULL, 0))
		return 1;
	for (u32 i = 0; i < SPIN_LIMIT; i++) {
		if (spinand_get_feature(SPINAND_REG_STATUS, &st))
			return 1;
		if (!(st & SPINAND_STATUS_OIP))
			break;
	}
	cached_page = ((st & SPINAND_STATUS_ECC_MASK) == SPINAND_STATUS_ECC_UNCORR)
		      ? 0xffffffffU : page;

	if (spinand_read_cache(NAND_PAGE_SIZE, &bbm, 1))
		return 1;

	return bbm != 0xff;
}

int nand_read_bytes(u32 peb, u32 offset, u32 len, u8 *dst)
{
	while (len > 0) {
		u32 page_in_blk = offset / NAND_PAGE_SIZE;
		u32 col = offset % NAND_PAGE_SIZE;
		u32 chunk = NAND_PAGE_SIZE - col;

		if (chunk > len)
			chunk = len;

		if (spinand_load_page(peb * NAND_PAGES_PER_BLOCK + page_in_blk))
			return -1;

		if (spinand_read_cache((u16)col, dst, chunk))
			return -1;

		dst += chunk;
		offset += chunk;
		len -= chunk;
	}
	return 0;
}
