// psf_cdrom (ghdl-synth netlist) in Verilator: same scenario as sim/cdunit/tb_cd.vhd
#include "Vpsf_cdrom.h"
#include "verilated.h"
#include <cstdio>
#include <cstring>
#include <cstdint>
static Vpsf_cdrom *t; static uint64_t cyc = 0;
static uint8_t sec[2352]; static int hstate = 0, hwait = 0, hidx = 0; static uint32_t hlba;
static int dmarun = 0, dmawords = 0, dmabad = 0; static uint32_t firstw[8];
static int bcd(int v){ return ((v/10)<<4)|(v%10); }
static void tick() {
	// inputs are set before the edge
	t->clk1x = 1; t->eval();
	cyc++;
	// HPS
	t->cd_hps_ack = 0; t->cd_hps_write = 0;
	if (hstate == 0 && t->cd_hps_req) { hstate = 1; hwait = 100; hlba = t->cd_hps_lba & 0xFFFFFF; printf("HPS req %u @%llu\n", hlba, (unsigned long long)cyc);
		memset(sec,0,sizeof(sec)); for(int i=1;i<11;i++) sec[i]=0xFF; sec[12]=bcd(hlba/4500); sec[13]=bcd((hlba/75)%60); sec[14]=bcd(hlba%75); sec[15]=2; sec[18]=8; sec[22]=8;
		for(int i=0;i<2048;i++) sec[24+i]=(uint8_t)((hlba-150)*7+i); }
	else if (hstate == 1) { if (--hwait == 0) { t->cd_hps_ack = 1; hstate = 4; hidx = 0; } }
	else if (hstate == 4) hstate = 2;
	else if (hstate == 2) { t->cd_hps_write = 1; t->cd_hps_data = sec[hidx*2] | (sec[hidx*2+1]<<8); if (++hidx == 1176) hstate = 3; }
	else if (hstate == 3) hstate = 0;
	// DMA
	if (dmarun && t->p2m_valid_o && t->p2m_accept_i) {
		uint32_t exp = 0; for (int b=0;b<4;b++) exp |= (uint32_t)(uint8_t)(16*7 + dmawords*4 + b) << (8*b);
		if (t->p2m_data_o != exp) dmabad++; if (dmawords < 8) firstw[dmawords] = t->p2m_data_o; dmawords++;
	}
	t->p2m_accept_i = dmarun && dmawords < 512;
	t->spu_tick = (cyc % 768) == 0;
	t->eval();
	t->clk1x = 0; t->eval();
}
static void wr8(int a, int d) {
	t->cfg_addr_i = 0x1800 + a; t->cfg_we_i = 1; t->cfg_sel_i = 1 << (a & 3); t->cfg_data_wr_i = (uint32_t)d << (8*(a&3)); t->cfg_stb_i = 1; t->cfg_cyc_i = 1;
	tick(); while (t->cfg_stall_o) tick(); t->cfg_stb_i = 0; tick();
}
static int rd8(int a) {
	t->cfg_addr_i = 0x1800 + a; t->cfg_we_i = 0; t->cfg_sel_i = 1 << (a & 3); t->cfg_stb_i = 1; t->cfg_cyc_i = 1;
	tick(); while (t->cfg_stall_o) tick(); t->cfg_stb_i = 0; tick();
	return (t->cfg_data_rd_o >> (8*(a&3))) & 0xFF;
}
static int waitint() { int f = 0; for (long n = 0; n < 3000000; n++) { wr8(0,1); f = rd8(3) & 7; if (f) break; } return f; }
int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv); t = new Vpsf_cdrom;
	t->reset = 1; t->hasCD = 1; t->LIDopen = 0; t->fastCD = 0; t->region = 0; t->cfg_stb_i = 0;
	for (int i=0;i<20;i++) tick(); t->reset = 0; for (int i=0;i<20;i++) tick();
	uint32_t ti[8] = {0x0101,0,0x0100,0,0,4499,2,0};
	for (int i=0;i<8;i++){ t->trackinfo_addr=i; t->trackinfo_data=ti[i]; t->trackinfo_write=1; tick(); t->trackinfo_write=0; tick(); }
	for (int i=0;i<70000;i++) tick();
	int f, v;
	wr8(0,1); wr8(3,0x1F); wr8(0,0); wr8(1,0x01); f=waitint(); v=rd8(1); printf("Getstat INT%d stat %02x @%llu\n", f, v, (unsigned long long)cyc); wr8(0,1); wr8(3,0x07);
	for (int i=0;i<30000;i++) tick();
	wr8(0,1); wr8(2,0x1F); wr8(0,1); wr8(3,0x1F);
	wr8(0,0); wr8(1,0x0A); f=waitint(); wr8(0,0); v=rd8(1); printf("Init INT%d stat %02x @%llu\n", f, v, (unsigned long long)cyc);
	wr8(0,1); wr8(3,31); f=waitint(); v=rd8(1); printf("Init2 INT%d stat %02x @%llu\n", f, v, (unsigned long long)cyc);
	wr8(0,1); wr8(3,31);
	wr8(0,0); wr8(2,0x80); wr8(1,0x0E); f=waitint(); printf("Setmode INT%d\n", f); wr8(0,1); wr8(3,31);
	wr8(0,0); wr8(2,0); wr8(2,2); wr8(2,0x16); wr8(1,2); f=waitint(); printf("Setloc INT%d\n", f); wr8(0,1); wr8(3,31);
	wr8(0,0); wr8(1,6); f=waitint(); wr8(0,0); v=rd8(1); printf("ReadN INT%d stat %02x @%llu\n", f, v, (unsigned long long)cyc); wr8(0,1); wr8(3,31);
	f=waitint(); wr8(0,0); v=rd8(1); printf("next INT%d stat %02x @%llu\n", f, v, (unsigned long long)cyc);
	wr8(0,1); wr8(3,31); wr8(0,0); wr8(3,0x80);
	dmarun = 1; for (int i=0;i<5000;i++) tick();
	printf("DMA words=%d bad=%d  w0=%08x w1=%08x\n", dmawords, dmabad, firstw[0], firstw[1]);
	return 0;
}
