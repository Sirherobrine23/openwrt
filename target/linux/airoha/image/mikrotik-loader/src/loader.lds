/* SPDX-License-Identifier: GPL-2.0-only */
OUTPUT_FORMAT("elf32-littlearm")
OUTPUT_ARCH(arm)
ENTRY(_start)

SECTIONS
{
	. = 0x88000000;

	_start_addr = .;

	.text : {
		*(.text.start)
		*(.text .text.*)
	}

	.rodata : ALIGN(4) {
		*(.rodata .rodata.*)
	}

	.data : ALIGN(4) {
		*(.data .data.*)
	}

	. = ALIGN(4);
	_edata = .;

	.bss (NOLOAD) : ALIGN(4) {
		_sbss = .;
		*(.bss .bss.*)
		*(COMMON)
		. = ALIGN(4);
		_ebss = .;
	}

	/DISCARD/ : {
		*(.ARM.exidx* .ARM.extab*)
		*(.comment)
		*(.note*)
		*(.eh_frame*)
	}
}
