// PS-FPGA MiSTer port - system test program (runs as BIOS from 0xBFC00000)
typedef unsigned int u32; typedef unsigned short u16; typedef unsigned char u8;
#define R32(a) (*(volatile u32*)(a))
#define R16(a) (*(volatile u16*)(a))
#define R8(a)  (*(volatile u8*)(a))
#define IO(o)  (0xBF801000 + (o))
#define GP0 R32(IO(0x810))
#define GP1 R32(IO(0x814))
#define RES ((volatile u32*)0xA0001000)

static void wait(int n){ for(volatile int i=0;i<n;i++); }
static void gpu_wait_cmd(void){ int t=200000; while(!(GP1 & (1<<26)) && --t); }
static void dma_wait(int ch){ int t=2000000; while((R32(IO(0x088+ch*0x10)) & (1<<24)) && --t); }


#ifdef MC_TEST
static u32 mc_ackmiss;
static u8 mc_byte(u8 v, int last){
	R8(IO(0x040)) = v;
	int t=20000; while(!(R16(IO(0x044)) & 2) && --t);
	u8 b = R8(IO(0x040));
	if (!last) { t = 20000; while(!(R16(IO(0x044)) & 0x200) && --t); if (!t) mc_ackmiss++; }
	R16(IO(0x04A)) = 0x1013;
	return b;
}
#endif
static u32 vram_read2(int x,int y){
	gpu_wait_cmd();
	GP0 = 0xC0000000; GP0 = (y<<16)|x; GP0 = 0x00010002;
	int t=200000; while(!(GP1 & (1<<27)) && --t);
	return GP0;
}

static u32 adpcm[64] __attribute__((aligned(16)));
static u32 rdbuf[64] __attribute__((aligned(16)));
static u32 mdec_in[8], mdec_out[128];
static u32 gpu_pkt[4];
static u32 cdbuf[512];
static u32 mdec_in2[600], mdec_out2[800];


int main(void){
	volatile u32 *ad = (volatile u32*)((u32)adpcm | 0xA0000000);
	volatile u32 *rb = (volatile u32*)((u32)rdbuf | 0xA0000000);
	volatile u32 *mi = (volatile u32*)((u32)mdec_in | 0xA0000000);
	volatile u32 *mo = (volatile u32*)((u32)mdec_out | 0xA0000000);
	volatile u32 *gp = (volatile u32*)((u32)gpu_pkt | 0xA0000000);
	int i;
	for(i=0;i<64;i++) RES[i]=0;
	RES[1]=1;

	// enable all DMA channels (priority default)
	R32(IO(0x0F0)) = 0x0FEDCBA9 | 0x08888888;
	R32(IO(0x0F4)) = 0;

	// ---------------- GPU
	GP1 = 0x00000000; GP1 = 0x03000000; GP1 = 0x08000001; GP1 = 0x05000000;
	GP1 = 0x06C60260; GP1 = 0x07040010;
	gpu_wait_cmd(); GP0 = 0xE1000400; GP0 = 0xE3000000; GP0 = 0xE4000000 | (239<<10) | 319; GP0 = 0xE5000000;
	gpu_wait_cmd(); GP0 = 0x020000FF; GP0 = 0x00000000; GP0 = 0x00F00140;              // red background
	gpu_wait_cmd(); GP0 = 0x28FF0000; GP0 = 0x00320032; GP0 = 0x00320096; GP0 = 0x00960032; GP0 = 0x00960096; // blue quad
	gpu_wait_cmd(); GP0 = 0x2000FF00; GP0 = 0x001400C8; GP0 = 0x0014012C; GP0 = 0x007800FA; // green triangle
	RES[2] = vram_read2(100,100);
	RES[3] = GP1;
	RES[1]=2;

	// ---------------- DMA2 -> GPU (block mode)
	gp[0] = 0x0200FFFF; gp[1] = (200<<16)|0; gp[2] = (32<<16)|64;
	GP1 = 0x04000002;
	R32(IO(0x0A0)) = (u32)gp & 0x1FFFFF; R32(IO(0x0A4)) = 0x00010003; R32(IO(0x0A8)) = 0x01000201;
	dma_wait(2);
	GP1 = 0x04000000;
	RES[4] = vram_read2(10,210);
	RES[1]=3;

	// ---------------- SPU: DMA write, DMA read back, play a voice
	for(i=0;i<64;i++){
		u32 w = ((i&3)==0) ? 0x88880400 : 0x88887777;    // header: shift 0 filter 0, flags 04 in block 0
		if((i&3)==0 && i==60) w = 0x88880300;           // last block: loop end + repeat
		if((i&3)==0 && i!=0 && i!=60) w = 0x88880000;
		ad[i] = w;
	}
	R16(IO(0xDAA)) = 0xC000; wait(100);
	R16(IO(0xDAC)) = 0x0004;
	R16(IO(0xDA6)) = 0x0200;
	R16(IO(0xDAA)) = 0xC020; { int t=10000; while(((R16(IO(0xDAE))&0x3F)!=0x20) && --t); }
	R32(IO(0x0C0)) = (u32)ad & 0x1FFFFF; R32(IO(0x0C4)) = 0x00040010; R32(IO(0x0C8)) = 0x01000201;
	dma_wait(4);
	{ int t=100000; while((R16(IO(0xDAE)) & 0x400) && --t); }
	R16(IO(0xDAA)) = 0xC000; { int t=10000; while(((R16(IO(0xDAE))&0x3F)!=0x00) && --t); }
	R16(IO(0xDA6)) = 0x0200;
	R16(IO(0xDAA)) = 0xC030; { int t=10000; while(((R16(IO(0xDAE))&0x3F)!=0x30) && --t); }
	R32(IO(0x0C0)) = (u32)rb & 0x1FFFFF; R32(IO(0x0C4)) = 0x00040010; R32(IO(0x0C8)) = 0x01000200;
	dma_wait(4);
	R16(IO(0xDAA)) = 0xC000;
	{ u32 mism=0, m0=0, m1=0; int first=-1; for(i=0;i<64;i++) if(rb[i]!=ad[i]) { mism++; if(i<32) m0|=1u<<i; else m1|=1u<<(i-32); if(first<0) first=i; } RES[5]=mism; RES[6]=rb[1]; RES[17]=rb[0]; RES[20]=m0; RES[21]=m1; RES[22]=first>=0?rb[first]:0; RES[23]=first; RES[24]=first>=0?ad[first]:0; }
	R16(IO(0xD80)) = 0x3FFF; R16(IO(0xD82)) = 0x3FFF;
	R16(IO(0xC00)) = 0x3FFF; R16(IO(0xC02)) = 0x3FFF;
	R16(IO(0xC04)) = 0x1000; R16(IO(0xC06)) = 0x0200;
	R16(IO(0xC08)) = 0x000F; R16(IO(0xC0A)) = 0x0000;
	R16(IO(0xD88)) = 0x0001; R16(IO(0xD8A)) = 0x0000;
	RES[1]=4;

	// ---------------- MDEC: one 15 bit macroblock with DC only coefficients
	R32(IO(0x824)) = 0x80000000; wait(50);
	R32(IO(0x824)) = 0x60000000;
	{ static const unsigned short cosT[64] = {
	  0x5A82,0x5A82,0x5A82,0x5A82,0x5A82,0x5A82,0x5A82,0x5A82, 0x7D8A,0x6A6D,0x471C,0x18F8,0xE708,0xB8E4,0x9593,0x8276,
	  0x7641,0x30FB,0xCF05,0x89BF,0x89BF,0xCF05,0x30FB,0x7641, 0x6A6D,0xE708,0x8276,0xB8E4,0x471C,0x7D8A,0x18F8,0x9593,
	  0x5A82,0xA57E,0xA57E,0x5A82,0x5A82,0xA57E,0xA57E,0x5A82, 0x471C,0x8276,0x18F8,0x6A6D,0x9593,0xE708,0x7D8A,0xB8E4,
	  0x30FB,0x89BF,0x7641,0xCF05,0xCF05,0x7641,0x89BF,0x30FB, 0x18F8,0xB8E4,0x6A6D,0x8276,0x7D8A,0x9593,0x471C,0xE708 };
#ifdef MDEC_INITDMA
	  // like libpress DecDCTPutEnv: command + table in one DMA0 transfer (MDEC_INITDMA=0 burst, 1 sync mode 1 block 33)
	  { volatile u32 *tb = (volatile u32*)((u32)mdec_in2 | 0xA0000000);
	    tb[0] = 0x40000001; for(i=0;i<32;i++) tb[1+i] = 0x02020202;
	    tb[33] = 0x60000000; for(i=0;i<32;i++) tb[34+i] = cosT[2*i] | ((u32)cosT[2*i+1] << 16);
	    R32(IO(0x0F0)) |= 0x88;
	    R32(IO(0x080)) = (u32)tb & 0x1FFFFF; R32(IO(0x084)) = (MDEC_INITDMA ? 0x00010021 : 0x00000021); R32(IO(0x088)) = (MDEC_INITDMA ? 0x01000201 : 0x11000201);
	    dma_wait(0); RES[54] = R32(IO(0x088)) | 0x1;
	    R32(IO(0x080)) = ((u32)tb & 0x1FFFFF) + 33*4; R32(IO(0x084)) = (MDEC_INITDMA ? 0x00010021 : 0x00000021); R32(IO(0x088)) = (MDEC_INITDMA ? 0x01000201 : 0x11000201);
	    dma_wait(0); RES[55] = R32(IO(0x088)) | 0x2; }
#else
	  R32(IO(0x820)) = 0x40000001;                                  // quant tables (luma+chroma), all 2
	  for(i=0;i<32;i++) R32(IO(0x820)) = 0x02020202;
	  wait(50);
	  R32(IO(0x820)) = 0x60000000;                                  // IDCT scale table
	  for(i=0;i<32;i++) R32(IO(0x820)) = cosT[2*i] | ((u32)cosT[2*i+1] << 16);
	  wait(50);
#endif
	}
	for(i=0;i<6;i++) mi[i] = 0xFE000400 | 0x40;          // placeholder, replaced below
	for(i=0;i<6;i++) mi[i] = 0xFE000400 | (0x40 + 0x20*i) | (((i*0x45)&0x3FF)<<16 & 0);  // q=1, DC varies per block ; end of block
	R32(IO(0x0F0)) |= 0x88;                               // ch0/ch1 enable
	R32(IO(0x080+0x10)) = (u32)mo & 0x1FFFFF; R32(IO(0x084+0x10)) = 0x00040020; R32(IO(0x088+0x10)) = 0x01000200;
	R32(IO(0x820)) = 0x38000006;
	R32(IO(0x080)) = (u32)mi & 0x1FFFFF; R32(IO(0x084)) = 0x00010006; R32(IO(0x088)) = 0x01000201;
	dma_wait(0);
	dma_wait(1);
	{ u32 x=0; for(i=0;i<128;i++) x ^= mo[i]; RES[7]=mo[0]; RES[8]=x; RES[18]=mo[127]; }
	RES[9] = R32(IO(0x824));
	// ---------------- MDEC 2: 3 colour macroblocks with AC coefficients, 15 bit then 24 bit
	{ volatile u32 *in2 = (volatile u32*)((u32)mdec_in2 | 0xA0000000);
	  volatile u32 *out2 = (volatile u32*)((u32)mdec_out2 | 0xA0000000);
	  volatile u16 *h = (volatile u16*)in2; int n = 0, b, k, fmt;
	  u32 seed = 12345;
	  for (b = 0; b < 18; b++) {
		seed = seed * 1103515245u + 12345u;
		h[n++] = (u16)((((seed >> 16) % 6 + 1) << 10) | ((seed >> 8) & 0x1FF));     // q, DC
#ifndef MDEC2_NAC
#define MDEC2_NAC 6
#endif
		for (k = 0; k < MDEC2_NAC; k++) {
			seed = seed * 1103515245u + 12345u;
#ifdef MDEC2_RUN0
			h[n++] = (u16)(((seed >> 4) & 0x3F));                                    // run 0, small level
#elif defined(MDEC2_SMALL)
			h[n++] = (u16)((((seed >> 20) & 7) << 10) | ((seed >> 4) & 0x1F));      // run, small positive level
#elif defined(MDEC2_NEG)
			h[n++] = (u16)((0u - ((seed >> 4) & 0x1F)) & 0x3FF);                     // run 0, small negative level
#elif defined(MDEC2_MID)
			h[n++] = (u16)(((seed >> 4) & 0xFF));                                    // run 0, level 0..255
#elif defined(MDEC2_BIGRUN0)
			h[n++] = (u16)(((seed >> 4) & 0x3FF));                                   // run 0, full level
#else
			h[n++] = (u16)((((seed >> 20) & 7) << 10) | ((seed >> 4) & 0x3FF));     // run, level
#endif
		}
		h[n++] = 0xFE00;
	  }
	  while (n & 63) h[n++] = 0xFE00;                 // pad to whole 32-word DMA blocks
	  int words = n / 2;
#ifdef MDEC2_ONLY15
	  for (fmt = 0; fmt < 1; fmt++) {
#else
	  for (fmt = 0; fmt < 2; fmt++) {
#endif
		int outw = fmt ? 3*192 : 3*128;
		for (i = 0; i < 800; i++) out2[i] = 0xDEADBEEF;
		R32(IO(0x824)) = 0x80000000; wait(50);
		R32(IO(0x824)) = 0x60000000;
		R32(IO(0x090)) = (u32)out2 & 0x1FFFFF; R32(IO(0x094)) = ((u32)(outw/32) << 16) | 32; R32(IO(0x098)) = 0x01000200;
#ifdef MDEC2_CMDDMA
		// command word as first word of the DMA0 stream (like libpress DecDCTin), stream padded to 32 words
		{ int k2; for (k2 = words; k2 > 0; k2--) in2[k2] = in2[k2-1]; in2[0] = (fmt ? 0x30000000 : 0x38000000) | words;
		  for (k2 = words + 1; k2 < words + 32; k2++) in2[k2] = 0xFE00FE00; }
		R32(IO(0x080)) = (u32)in2 & 0x1FFFFF; R32(IO(0x084)) = ((u32)(words/32 + 1) << 16) | 32; R32(IO(0x088)) = 0x01000201;
		dma_wait(0);
#ifndef NOSHIFTBACK
		{ int k2; for (k2 = 0; k2 < words; k2++) in2[k2] = in2[k2+1]; }
#endif
#else
		R32(IO(0x820)) = (fmt ? 0x30000000 : 0x38000000) | words;   // 24 bit (fmt 2) / 15 bit (fmt 3)
		R32(IO(0x080)) = (u32)in2 & 0x1FFFFF; R32(IO(0x084)) = ((u32)(words/32) << 16) | 32; R32(IO(0x088)) = 0x01000201;
#endif
#ifdef MDEC2_POLL
		{ volatile u32 junk; int t = 4000000; while ((R32(IO(0x098)) & 0x01000000) && --t) { junk = R32(IO(0x824)); } RES[52+fmt] = t; }
#endif
		dma_wait(0);
		dma_wait(1);
		{ u32 x = 0, sum = 0, bad = 0; for (i = 0; i < outw; i++) { x ^= out2[i] * (i + 1); sum += out2[i]; } for (i = outw; i < outw + 8; i++) if (out2[i] != 0xDEADBEEF) bad++;
		  RES[40 + fmt*4] = x; RES[41 + fmt*4] = sum; RES[42 + fmt*4] = out2[0]; RES[43 + fmt*4] = out2[outw-1] | (bad << 28); }
	  }
	  RES[48] = R32(IO(0x824)); RES[49] = words;
	}
	RES[1]=5;

	// ---------------- CD-ROM: Getstat
	R8(IO(0x800)) = 1; R8(IO(0x803)) = 0x1F;   // ack all
	R8(IO(0x800)) = 0; R8(IO(0x801)) = 0x01;   // Getstat
	{ int t=400000; u8 fl=0; do { R8(IO(0x800)) = 1; fl = R8(IO(0x803)) & 7; } while(!fl && --t);
	  u8 st = R8(IO(0x801)); RES[10] = (t?0x10000:0) | (fl<<8) | st;
	  R8(IO(0x800)) = 1; R8(IO(0x803)) = 0x07; }
	RES[1]=6;

	// ---------------- pad 1
	R16(IO(0x048)) = 0x000D; R16(IO(0x04E)) = 0x0088; R16(IO(0x04A)) = 0x1003; wait(500);
	{ u8 tx[5] = {0x01,0x42,0,0,0}; u32 r0=0, r1=0;
	  for(i=0;i<5;i++){
		R8(IO(0x040)) = tx[i];
		int t=20000; while(!(R16(IO(0x044)) & 2) && --t);
		u8 b = R8(IO(0x040));
		if(i<4) r0 |= (u32)b << (8*i); else r1 = b | (t?0x100:0);
#ifndef PADFAST
		wait(300);
#endif
		R16(IO(0x04A)) = 0x1013;
	  }
	  R16(IO(0x04A)) = 0x0000;
	  RES[11]=r0; RES[12]=r1; }
	RES[1]=7;

	// ---------------- GTE: SQR
	{ u32 a,b,c;
	  __asm__ volatile("li $t0,3\n mtc2 $t0,$9\n li $t0,4\n mtc2 $t0,$10\n li $t0,5\n mtc2 $t0,$11\n nop\n nop\n .word 0x4AA00428\n" ::: "t0");
	  __asm__ volatile("mfc2 %0,$25\n nop\n mfc2 %1,$26\n nop\n mfc2 %2,$27\n nop\n" : "=r"(a),"=r"(b),"=r"(c));
	  RES[14]=a; RES[15]=b; RES[16]=c; }
	RES[1]=8;


#ifdef CDREAD_TEST
	// ---------------- CD-ROM: Setloc 00:02:16, ReadN, DMA3 one sector
	{ volatile u32 *cb = (volatile u32*)((u32)cdbuf | 0xA0000000);
	  int t; u8 fl;
	  #define CDWAIT(mask) { t=3000000; do { R8(IO(0x800)) = 1; fl = R8(IO(0x803)) & 7; } while(!(fl & (mask)) && --t); }
	  #define CDACK() { R8(IO(0x800)) = 1; R8(IO(0x803)) = 0x1F; }
	  for(i=0;i<512;i++) cb[i]=0;
	  R8(IO(0x800)) = 1; R8(IO(0x802)) = 0x1F;                               // interrupt enable
	  CDACK();
	  R8(IO(0x800)) = 0; R8(IO(0x801)) = 0x0A;                               // Init: INT3 then INT2
	  CDWAIT(7); CDACK(); CDWAIT(7); RES[24] = (fl<<8) | R8(IO(0x801)); CDACK();
	  R8(IO(0x800)) = 0; R8(IO(0x802)) = 0x80; R8(IO(0x801)) = 0x0E;        // Setmode double speed
	  CDWAIT(7); RES[25] = (fl<<8) | R8(IO(0x801)); CDACK();
	  R8(IO(0x800)) = 0; R8(IO(0x802)) = 0x00; R8(IO(0x802)) = 0x02; R8(IO(0x802)) = 0x16; R8(IO(0x801)) = 0x02;  // Setloc
	  CDWAIT(7); CDACK();
	  R8(IO(0x800)) = 0; R8(IO(0x801)) = 0x06;                               // ReadN
	  CDWAIT(7); RES[26] = (fl<<8) | R8(IO(0x801)); CDACK();
	  CDWAIT(1); RES[27] = (fl<<8) | (t?0x10000:0) | R8(IO(0x801));          // INT1 data ready
	  R8(IO(0x800)) = 0; R8(IO(0x803)) = 0x80;                               // want data
	  CDACK();
	  R32(IO(0x0B0)) = (u32)cb & 0x1FFFFF; R32(IO(0x0B4)) = 0x00010200; R32(IO(0x0B8)) = 0x11000000;
	  dma_wait(3);
	  R8(IO(0x800)) = 0; R8(IO(0x803)) = 0x00;
	  R8(IO(0x800)) = 0; R8(IO(0x801)) = 0x09;                               // Pause
	  CDWAIT(7); CDACK();
	  RES[28] = cb[0]; RES[29] = cb[1]; RES[30] = cb[511];
	  { u32 bad=0; const u8 *p=(const u8*)cb; for(i=0;i<2048;i++) if(((volatile u8*)cb)[i] != (u8)(16*7+i)) bad++; RES[31]=bad; }
	}
	RES[1]=10;
#endif

	// ---------------- VBLANK irq + timer
	R32(IO(0x070)) = 0;
	{ int t=0; while(!(R32(IO(0x070)) & 1) && t < 2000000) t++; RES[13]=t; }
	RES[19] = R32(IO(0x070));
#ifdef ILACE_TEST
	// ---------------- 480i: which line parity does a rectangle land on, vs GPUSTAT.31 (drawing odd lines)
	GP1 = 0x08000027;                                  // 640x480 interlaced
	gpu_wait_cmd(); GP0 = 0xE1000000; GP0 = 0xE3000000; GP0 = 0xE4000000 | (479<<10) | 639; GP0 = 0xE5000000;
	gpu_wait_cmd(); GP0 = 0x02000000; GP0 = 0x00000000; GP0 = 0x00100010;   // clear 16x16 (fill ignores interlace)
	for (i = 0; i < 4; i++) {
		u32 s0 = GP1 & 0x80000000, t = 3000000;
		while ((GP1 & 0x80000000) == s0 && --t);           // wait for a field change
		u32 st = GP1;
		gpu_wait_cmd(); GP0 = 0x60000000 | (0x10 << (8*(i%3))); GP0 = 0x00000000; GP0 = 0x00040004;  // 4x4 at (0,0)
		gpu_wait_cmd();
		u32 l = 0, k; for (k = 0; k < 4; k++) l |= ((vram_read2(0, k) & 0x7FFF) ? 1u : 0u) << k;
		RES[50 + i] = (st & 0x80000000) | (t ? 0x100 : 0) | l;
		gpu_wait_cmd(); GP0 = 0x02000000; GP0 = 0x00000000; GP0 = 0x00100010;
	}
#endif
#ifdef MC_TEST
	// ---------------- memory card 1: write sector 5, read it back, read sector 6 (from the image)
	R16(IO(0x048)) = 0x000D; R16(IO(0x04E)) = 0x0088; wait(500);
	{ u8 st[4]; u32 i2, rsum = 0, bad = 0; u8 chk;
	  mc_ackmiss = 0;
	  R16(IO(0x04A)) = 0x1003; wait(300);
	  mc_byte(0x81,0); st[0] = mc_byte(0x57,0); mc_byte(0,0); mc_byte(0,0); mc_byte(0x00,0); mc_byte(0x05,0);
	  chk = 0x05;
	  for (i2 = 0; i2 < 128; i2++) { u8 d = (u8)(i2 ^ 0xA5); chk ^= d; mc_byte(d,0); }
	  mc_byte(chk,0); mc_byte(0,0); mc_byte(0,0); st[1] = mc_byte(0,1);
	  R16(IO(0x04A)) = 0; wait(2000);
	  R16(IO(0x04A)) = 0x1003; wait(300);
	  mc_byte(0x81,0); st[2] = mc_byte(0x52,0); mc_byte(0,0); mc_byte(0,0); mc_byte(0x00,0); mc_byte(0x05,0);
	  mc_byte(0,0); mc_byte(0,0); mc_byte(0,0); mc_byte(0,0);
	  for (i2 = 0; i2 < 128; i2++) { u8 d = mc_byte(0,0); if (d != (u8)(i2 ^ 0xA5)) bad++; }
	  mc_byte(0,0); st[3] = mc_byte(0,0);
	  R16(IO(0x04A)) = 0; wait(2000);
	  R16(IO(0x04A)) = 0x1003; wait(300);
	  mc_byte(0x81,0); mc_byte(0x52,0); mc_byte(0,0); mc_byte(0,0); mc_byte(0x00,0); mc_byte(0x06,0);
	  mc_byte(0,0); mc_byte(0,0); mc_byte(0,0); mc_byte(0,0);
	  for (i2 = 0; i2 < 128; i2++) { u8 d = mc_byte(0,0); u32 a = 6*128 + i2; if (d != (u8)(a*7 + (a>>7))) bad += 0x100; rsum += d; }
	  mc_byte(0,0); mc_byte(0,0);
	  R16(IO(0x04A)) = 0;
	  RES[56] = st[0] | (st[1] << 8) | (st[2] << 16) | (st[3] << 24);
	  RES[57] = bad; RES[58] = mc_ackmiss; RES[59] = rsum; }
#endif
#ifdef ILACE2_TEST
	// ---------------- game-like init while the BIOS 480i mode is still active: fills of many shapes
	GP1 = 0x08000027; gpu_wait_cmd(); GP0 = 0xE1000000; GP0 = 0xE3000000; GP0 = 0xE4000000 | (511<<10) | 1023; GP0 = 0xE5000000;
	{ static const u32 fl[][2] = { {0x00000000, 0x02000400}, {0x00000000, 0x01FF0400}, {0x00010000, 0x00010010}, {0x00000000, 0x00010010},
	                               {0x01F00000, 0x00100100}, {0x00F00140, 0x00F00140}, {0x00010000, 0x00020020}, {0x01FF0000, 0x00010400},
	                               {0x00000000, 0x00000010}, {0x00050003, 0x00030003} };
	  u32 k, worst = 0, tos = 0;
	  for (k = 0; k < sizeof(fl)/sizeof(fl[0]); k++) {
		gpu_wait_cmd(); GP0 = 0x02123456; GP0 = fl[k][0]; GP0 = fl[k][1];
		{ u32 t = 0; while (!((GP1 & 0x14000000) == 0x14000000) && t < 3000000) t++; if (t >= 3000000) tos |= 1u << k; if (t > worst) worst = t; }
	  }
	  RES[60] = worst; RES[61] = tos; RES[62] = GP1;
	  GP1 = 0x00000000; wait(100); RES[63] = GP1;           // GP1(00) reset like ResetGraph
	  gpu_wait_cmd(); GP0 = 0x02000000; GP0 = 0; GP0 = 0x02000400;
	  { u32 t = 0; while (!((GP1 & 0x14000000) == 0x14000000) && t < 3000000) t++; RES[60] |= t << 16; }
	}
#endif
#ifdef MDEC3_TEST
	// ---------------- MDEC 3: like a movie player (libpress strplay): one DMA0 for the whole frame,
	// DMA1 slice by slice (15 macroblocks = 16x240), next slice started after the previous one finished
	{ volatile u16 *h = (volatile u16*)0xA0120000; volatile u32 *in3 = (volatile u32*)0xA0120000;
	  volatile u32 *out3 = (volatile u32*)0xA0100000; int n = 0, b, k, sl;
	  u32 seed = 777;
	  for (b = 0; b < MDEC3_MB*6; b++) {
		seed = seed * 1103515245u + 12345u;
		h[n++] = (u16)((((seed >> 16) % 6 + 1) << 10) | ((seed >> 8) & 0x3FF));
		for (k = 0; k < 4; k++) { seed = seed * 1103515245u + 12345u; h[n++] = (u16)((((seed >> 20) & 3) << 10) | ((seed >> 4) & MDEC3_LVL)); }
		h[n++] = 0xFE00;
	  }
	  while (n & 63) h[n++] = 0xFE00;
	  { int words = n / 2, mbw = MDEC3_24 ? 192 : 128;
	    for (i = 0; i < MDEC3_MB*mbw + 16; i++) out3[i] = 0xDEADBEEF;
	    R32(IO(0x824)) = 0x80000000; wait(50); R32(IO(0x824)) = 0x60000000;
	    while (R32(IO(0x824)) & 0x20000000);                          // DecDCTinSync
	    R32(IO(0x820)) = (MDEC3_24 ? 0x30000000 : 0x38000000) | words; // DecDCTin: command by CPU
#ifndef MDEC3_BS
#define MDEC3_BS 32
#endif
	    R32(IO(0x080)) = 0x120000; R32(IO(0x084)) = ((u32)(words/MDEC3_BS) << 16) | MDEC3_BS; R32(IO(0x088)) = 0x01000201;
	    for (sl = 0; sl < MDEC3_MB/15; sl++) {                        // DecDCTout per slice
	      int sw = 15*mbw;
	      R32(IO(0x090)) = 0x100000 + sl*sw*4; R32(IO(0x094)) = ((u32)(sw/32) << 16) | 32; R32(IO(0x098)) = 0x01000200;
	      { int t = 3000000; while ((R32(IO(0x098)) & 0x01000000) && --t); if (sl < 6) RES[64+sl] = t; if (!t) RES[79]++; }   // DecDCToutSync
#ifdef MDEC3_LOADIMG
	      // like the game: LoadImage of the finished slice to VRAM via DMA2 (GPU, memory -> peripheral),
	      // wait for it before the next DecDCTout (DMA2 shares the m2p engine with DMA0 -> MDEC)
	      { int t = 3000000;
	        R32(IO(0x0F0)) |= 0x888;
	        GP1 = 0x04000002; gpu_wait_cmd();
	        GP0 = 0xA0000000; GP0 = (u32)(sl*16); GP0 = (240u << 16) | 16u;
	        R32(IO(0x0A0)) = 0x100000 + sl*sw*4; R32(IO(0x0A4)) = ((u32)(sw/16) << 16) | 16; R32(IO(0x0A8)) = 0x01000201;
	        while ((R32(IO(0x0A8)) & 0x01000000) && --t); if (sl == 0 || (u32)t < RES[76]) RES[76] = t; if (!t) RES[77]++; RES[78] = sl + 1; }
#else
	      wait(2000);                                                 // LoadImage etc.
#endif
	    }
	    { int t = 3000000; while ((R32(IO(0x088)) & 0x01000000) && --t); RES[70] = t; }
	    { u32 x = 0, bad = 0; for (i = 0; i < MDEC3_MB*mbw; i++) x ^= out3[i] * (i + 1);
	      for (i = MDEC3_MB*mbw; i < MDEC3_MB*mbw + 16; i++) if (out3[i] != 0xDEADBEEF) bad++;
	      RES[71] = x; RES[72] = bad; RES[73] = R32(IO(0x824)); RES[74] = words; }
	  }
	}
#endif
#ifdef DS_TEST
	// ---------------- DualShock: read, enter config, query, set analog+lock, exit config, read analog
	R16(IO(0x048)) = 0x000D; R16(IO(0x04E)) = 0x0088;
	{ static const u8 seq[6][9] = { {0x01,0x42,0,0,0,0,0,0,0}, {0x01,0x43,0,0x01,0,0,0,0,0}, {0x01,0x45,0,0,0,0,0,0,0},
	                                {0x01,0x44,0,0x01,0x03,0,0,0,0}, {0x01,0x43,0,0x00,0,0,0,0,0}, {0x01,0x42,0,0,0,0,0,0,0} };
	  int q, j;
	  for (q = 0; q < 6; q++) {
		u8 r[9]; int n = 9;
		R16(IO(0x04A)) = 0x1003; wait(300);
		for (j = 0; j < n; j++) {
			R8(IO(0x040)) = seq[q][j];
			int t = 20000; while(!(R16(IO(0x044)) & 2) && --t);
			r[j] = R8(IO(0x040));
			if (j == 1) n = 3 + 2 * (r[1] & 0x0F);
			wait(300);
			R16(IO(0x04A)) = 0x1013;
		}
		R16(IO(0x04A)) = 0; wait(2000);
		RES[64 + 2*q] = r[1] | (r[2] << 8) | (r[3] << 16) | (r[4] << 24);
		RES[65 + 2*q] = (n > 5) ? (r[5] | (r[6] << 8) | (r[7] << 16) | (r[8] << 24)) : 0xEEEEEEEE;
	  }
	}
#endif
	RES[1]=9;

	RES[0] = 0xD0D0CAFE;
	// flush L2 (128KB, 2 ways): read aliases of the result lines
	{ volatile u32 s=0; u32 a; for(a=0xA0080000; a<0xA0100000; a+=32) s += *(volatile u32*)a; }
	for(;;);
}
