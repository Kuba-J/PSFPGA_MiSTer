    .set noreorder
    .section .boot, "ax"
    .globl _start
_start:
    lui   $sp, 0x801F
    ori   $sp, $sp, 0xFF00
    lui   $t0, 0x4000          # enable COP2, interrupts off
    mtc0  $t0, $12
    nop
    # copy program from ROM to RAM (KSEG0, cached)
    la    $t0, __text_lma
    la    $t1, __text_start
    la    $t2, __text_end
    lui   $t5, 0x2000          # write through KSEG1 (uncached)
    or    $t1, $t1, $t5
    or    $t2, $t2, $t5
1:  lw    $t3, 0($t0)
    addiu $t0, $t0, 4
    sw    $t3, 0($t1)
    addiu $t1, $t1, 4
    sltu  $t4, $t1, $t2
    bnez  $t4, 1b
    nop
    la    $t0, main
    jr    $t0
    nop
