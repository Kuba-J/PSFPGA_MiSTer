# EXE side-loader stub. Lives in expansion region 1 at 1F000100h (DDR 0x1000100).
# The EXE file (with its 2 KB header) is stored at 1F001000h.
# Word 0..3: trampoline, fetched in place of the shell entry line 80030000h.
	.set noreorder
	.set noat
	.text
	.globl _start
_start:
	lui   $t0, 0x9F00
	ori   $t0, $t0, 0x0110
	jr    $t0
	nop
# 9F000110h: loader (kseg0, runs from the I-cache)
	lui   $t0, 0xBF00
	ori   $t0, $t0, 0x1000      # t0 = EXE header
	lw    $t1, 0x18($t0)        # t_addr
	lw    $t2, 0x1C($t0)        # t_size
	addiu $t3, $t0, 0x800       # source = text
copy:
	blez  $t2, copied
	nop
	lw    $t4, 0($t3)
	addiu $t3, $t3, 4
	addiu $t2, $t2, -4
	sw    $t4, 0($t1)
	b     copy
	addiu $t1, $t1, 4
copied:
	lw    $t1, 0x28($t0)        # b_addr
	lw    $t2, 0x2C($t0)        # b_size
	nop
bss:
	blez  $t2, bssdone
	nop
	sb    $zero, 0($t1)
	addiu $t2, $t2, -1
	b     bss
	addiu $t1, $t1, 1
bssdone:
	lw    $t1, 0x30($t0)        # s_addr
	lw    $t2, 0x34($t0)        # s_size
	lw    $gp, 0x14($t0)        # gp0
	beq   $t1, $zero, nostack
	addu  $t1, $t1, $t2
	move  $sp, $t1
	move  $fp, $t1
nostack:
	lw    $s0, 0x10($t0)        # pc0
	li    $t2, 0xA0
	jalr  $t2                   # A(44h) FlushCache
	li    $t1, 0x44
	move  $a0, $zero
	jr    $s0
	move  $a1, $zero
