/* SPDX-License-Identifier: GPL-2.0-only */
#include "uart.h"

#define UART1_BASE	0x1fbf0000U
#define UART_THR	(UART1_BASE + 0x00)
#define UART_LSR	(UART1_BASE + 0x14)
#define UART_LSR_THRE	BIT(5)

void uart_putc(char c)
{
	if (c == '\n')
		uart_putc('\r');

	while (!(readl(UART_LSR) & UART_LSR_THRE))
		;
	writel((u32)(u8)c, UART_THR);
}

void uart_puts(const char *s)
{
	while (*s)
		uart_putc(*s++);
}

void uart_puthex(u32 v)
{
	static const char hex[] = "0123456789abcdef";

	uart_puts("0x");
	for (int i = 28; i >= 0; i -= 4)
		uart_putc(hex[(v >> i) & 0xf]);
}

void uart_putdec(u32 v)
{
	char buf[12];
	int i = 0;

	if (v == 0) {
		uart_putc('0');
		return;
	}
	while (v && i < 11) {
		buf[i++] = '0' + (v % 10);
		v /= 10;
	}
	while (i > 0)
		uart_putc(buf[--i]);
}
