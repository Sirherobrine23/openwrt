/* SPDX-License-Identifier: GPL-2.0-only */

	.section .text.start, "ax"
	.global _start
	.global boot_linux

_start:
	/* Disable IRQ/FIQ and ensure SVC mode */
	cpsid	if

	/* Self-relocate to link address (0x88000000) if loaded elsewhere */
	adr	r0, _start
	ldr	r1, =_start_addr
	cmp	r0, r1
	beq	1f

	ldr	r2, =_edata
	sub	r2, r2, r1		/* size = _edata - _start_addr */
	cmp	r0, r1
	bhi	copy_fwd

	/* Copy backwards in case ranges overlap */
	add	r0, r0, r2
	add	r1, r1, r2
copy_bwd:
	subs	r2, r2, #4
	ldrge	r3, [r0, #-4]!
	strge	r3, [r1, #-4]!
	bgt	copy_bwd
	b	jump_reloc

copy_fwd:
	subs	r2, r2, #4
	ldrge	r3, [r0], #4
	strge	r3, [r1], #4
	bgt	copy_fwd

jump_reloc:
	/* Ensure instruction cache sees relocated code */
	dsb
	mov	r0, #0
	mcr	p15, 0, r0, c7, c5, 0	/* ICIALLU */
	isb
	ldr	pc, =1f

1:
	/* Clear .bss */
	ldr	r0, =_sbss
	ldr	r1, =_ebss
	mov	r2, #0
2:
	cmp	r0, r1
	strlo	r2, [r0], #4
	blo	2b

	/* Set up stack in high RAM (512 MiB DRAM: 0x80000000..0x9fffffff) */
	ldr	sp, =0x8f000000

	/* Build 1:1 flat L1 section table (16 KiB @ 0x88f00000) and enable MMU + caches */
	ldr	r0, =0x88f00000		/* 16 KiB aligned TTBR0 */
	mov	r1, #0			/* section index 0..4095 */
	ldr	r4, =0x00000c02		/* Strongly-Ordered Device, RW */
	ldr	r5, =0x00011c0e		/* Normal WBWA Cacheable, Shareable, RW */
3:
	cmp	r1, #0x800
	blo	4f
	cmp	r1, #0xa00
	blo	5f
4:
	orr	r2, r4, r1, lsl #20
	b	6f
5:
	orr	r2, r5, r1, lsl #20
6:
	str	r2, [r0, r1, lsl #2]
	add	r1, r1, #1
	cmp	r1, #4096
	blo	3b

	/* Invalidate TLB, I-cache, branch predictor */
	mov	r1, #0
	mcr	p15, 0, r1, c8, c7, 0	/* TLBIALL */
	mcr	p15, 0, r1, c7, c5, 0	/* ICIALLU */
	mcr	p15, 0, r1, c7, c5, 6	/* BPIALL */
	mcr	p15, 0, r1, c2, c0, 2	/* TTBCR = 0 */
	mvn	r1, #0
	mcr	p15, 0, r1, c3, c0, 0	/* DACR = Manager */
	mcr	p15, 0, r0, c2, c0, 0	/* TTBR0 */
	dsb
	isb

	/* Enable MMU, D-cache, branch prediction, I-cache */
	mrc	p15, 0, r1, c1, c0, 0
	orr	r1, r1, #(1 << 0)	/* M: MMU */
	orr	r1, r1, #(1 << 2)	/* C: D-cache */
	orr	r1, r1, #(1 << 11)	/* Z: branch prediction */
	orr	r1, r1, #(1 << 12)	/* I: I-cache */
	mcr	p15, 0, r1, c1, c0, 0
	isb

	bl	main

halt:
	wfi
	b	halt

/*
 * void boot_linux(u32 entry, u32 dtb_addr)
 * Clean/invalidate caches, disable MMU/caches, jump to Linux Image.
 */
boot_linux:
	mov	r4, r0			/* entry */
	mov	r5, r1			/* dtb_addr */

	cpsid	if

	/* Clean and invalidate entire D-cache by set/way (ARMv7) */
	mrc	p15, 1, r0, c0, c0, 1	/* CLIDR */
	ands	r3, r0, #0x07000000
	mov	r3, r3, lsr #23		/* LoC << 1 */
	beq	cache_done
	mov	r10, #0			/* cache level << 1 */
loop_level:
	add	r2, r10, r10, lsr #1
	mov	r1, r0, lsr r2
	and	r1, r1, #7
	cmp	r1, #2
	blt	skip_level
	mcr	p15, 2, r10, c0, c0, 0	/* CSSELR */
	isb
	mrc	p15, 1, r1, c0, c0, 0	/* CCSIDR */
	and	r2, r1, #7
	add	r2, r2, #4		/* line len shift */
	ldr	r6, =0x3ff
	ands	r6, r6, r1, lsr #3	/* max way */
	clz	r7, r6			/* way shift */
	ldr	r8, =0x7fff
	ands	r8, r8, r1, lsr #13	/* max set */
loop_set:
	mov	r9, r6
loop_way:
	orr	r11, r10, r9, lsl r7
	orr	r11, r11, r8, lsl r2
	mcr	p15, 0, r11, c7, c14, 2	/* DCCISW */
	subs	r9, r9, #1
	bge	loop_way
	subs	r8, r8, #1
	bge	loop_set
skip_level:
	add	r10, r10, #2
	cmp	r3, r10
	bgt	loop_level
cache_done:
	dsb

	/* Disable MMU, D-cache, I-cache, branch prediction */
	mrc	p15, 0, r0, c1, c0, 0	/* SCTLR */
	bic	r0, r0, #(1 << 0)	/* M: MMU */
	bic	r0, r0, #(1 << 2)	/* C: D-cache */
	bic	r0, r0, #(1 << 11)	/* Z: branch prediction */
	bic	r0, r0, #(1 << 12)	/* I: I-cache */
	mcr	p15, 0, r0, c1, c0, 0
	isb

	/* Invalidate I-cache and branch predictor */
	mov	r0, #0
	mcr	p15, 0, r0, c7, c5, 0	/* ICIALLU */
	mcr	p15, 0, r0, c7, c5, 6	/* BPIALL */
	dsb
	isb

	/* ARM Linux boot protocol: r0 = 0, r1 = ~0, r2 = dtb_addr */
	mov	r0, #0
	mvn	r1, #0
	mov	r2, r5
	bx	r4

	.section .note.GNU-stack,"",%progbits
