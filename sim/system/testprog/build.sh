set -e
CC=mipsel-linux-gnu-gcc
F="-march=r3000 -mabi=32 -msoft-float -mno-abicalls -fno-pic -G0 -O1 -ffreestanding -fno-builtin -nostdlib -mno-llsc -fno-delete-null-pointer-checks"
$CC $F -c crt0.S -o crt0.o
$CC $F $TF -c test.c -o test.o
mipsel-linux-gnu-ld -T link.ld -o test.elf crt0.o test.o
mipsel-linux-gnu-objcopy -O binary -j .boot -j .text test.elf test.bin
mipsel-linux-gnu-objdump -h test.elf | grep -E "text|data|bss"
ls -la test.bin
