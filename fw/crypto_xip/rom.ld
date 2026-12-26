ENTRY(_start)
MEMORY {
    ROM (rx) : ORIGIN = 0x50000, LENGTH = 700K
    RAM (rw) : ORIGIN = 0x400, LENGTH = 7K
}
mailbox = 0;
stack_top = ORIGIN(RAM) + LENGTH(RAM);
SECTIONS {
    .text : { KEEP(*(.entry)) *(.text*) *(.rodata*) *(.srodata*) } > ROM
    .data : { *(.data*) *(.sdata*) } > RAM
    .bss (NOLOAD) : {
        bss_begin = .;
        *(.bss*) *(.sbss*) *(COMMON)
        . = ALIGN(4);
        bss_end = .;
    } > RAM
    ASSERT(SIZEOF(.data) == 0, "XIP requires immutable initialized data")
    /DISCARD/ : { *(.comment) *(.eh_frame*) }
}
