# Assembles the EXE loader stub and prints the exe_rom table for rtl/mister/psf_core.sv
set -e
mipsel-linux-gnu-as -march=r3000 -mabi=32 -o stub.o stub.S
mipsel-linux-gnu-objcopy -O binary -j .text stub.o stub.bin
python3 -c "
import struct
b=open('stub.bin','rb').read()
for i,h in enumerate(struct.unpack('<%dH'%(len(b)//2),b)): print(\"\t\t7'd%d: exe_rom = 16'h%04X;\"%(i,h))
print('EXE_STUB_N =',len(b)//2)"
