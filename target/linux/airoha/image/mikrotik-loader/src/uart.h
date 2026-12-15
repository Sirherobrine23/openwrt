/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _UART_H
#define _UART_H

#include "types.h"

void uart_putc(char c);
void uart_puts(const char *s);
void uart_puthex(u32 v);
void uart_putdec(u32 v);

#endif
