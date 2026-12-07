// emu-level testbench: PSX.sv with stubbed hps_io/plls, BIOS download through ioctl, VGA capture
#include "Vemu_tb.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <deque>
static const uint32_t DDR_BYTES = 64u << 20;
static uint8_t *ddr;
struct RdReq { uint32_t addr; int beats; int delay; };

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	const char *bios = argc > 1 ? argv[1] : "boot.rom";
	uint64_t max_ps = (argc > 2 ? strtoull(argv[2], 0, 0) : 100) * 1000000000ull; // ms -> ps
	ddr = (uint8_t*)calloc(DDR_BYTES, 1);
	static uint8_t biosbuf[512*1024];
	FILE *f = fopen(bios, "rb"); if (!f) { printf("no bios\n"); return 1; }
	size_t n = fread(biosbuf, 1, sizeof(biosbuf), f); fclose(f);
	int lat_min = getenv("LATMIN") ? atoi(getenv("LATMIN")) : 12, lat_rnd = getenv("LATRND") ? atoi(getenv("LATRND")) : 1;

	Vemu_tb *top = new Vemu_tb;
	top->tb_clk1x = top->tb_clk2x = top->tb_clkvid = 0; top->tb_clk3x = 0;
	top->tb_ioctl_download = 0; top->tb_ioctl_wr = 0; top->tb_ioctl_index = 0;
	for (int i = 0; i < 4; i++) top->tb_status[i] = 0;
	top->DDRAM_BUSY = 1; top->DDRAM_DOUT_READY = 0;
	top->eval();

	const uint64_t H2 = 7380, HV = 9312, H3 = 4920;   // half periods in ps: clk2x 67.74 MHz, clkvid 53.69 MHz
	uint64_t t = 0, t2 = H2, tv = HV, t3 = H2; int ph2 = 0;   // clk3x rising edges aligned with clk1x
	std::deque<RdReq> rdq; int wr_left = 0; uint32_t wr_addr = 0; uint32_t lfsr = 0xACE1;
	uint64_t c1 = 0, c2 = 0; size_t ld_pos = 0; int ld_state = 0; uint64_t ld_t0 = 0;
	static uint8_t frame[1024*512*3]; int fx = 0, fy = 0, frames = 0, last_vs = 0, last_hs = 0, maxx = 0, maxy = 0, lines_de = 0;
	int errs = 0; uint64_t pix_nonblack = 0;
	while (t < max_ps) {
		if (t3 < t2 && t3 < tv) { t = t3; t3 += H3; top->tb_clk3x ^= 1; top->eval(); continue; }
		if (t3 == t2) { t3 += H3; top->tb_clk3x ^= 1; }   // aligned clk3x edge evaluated together with clk2x
		bool e2 = (t2 <= tv); t = e2 ? t2 : tv;
		if (e2) {
			t2 += H2; ph2 ^= 1; top->tb_clk2x = ph2;
			bool rise2 = ph2; bool rise1 = false;
			if (rise2) { c2++; if (c2 & 1) { top->tb_clk1x = 1; rise1 = true; } else top->tb_clk1x = 0; }
			if (rise2) {
				// Avalon slave sampled at the clk2x edge
				bool busy = top->DDRAM_BUSY;
				int rd = top->DDRAM_RD, we = top->DDRAM_WE, bc = top->DDRAM_BURSTCNT;
				if ((rd || we) && (bc == 0 || bc > 128)) { if (errs++ < 10) printf("AVALON burstcount %d\n", bc); }
				if (!busy) {
					if (rd) rdq.push_back({(uint32_t)(top->DDRAM_ADDR & 0x1FFFFFF) * 8, bc ? bc : 1, lat_min + (int)(lfsr % lat_rnd)});
					if (we) {
						if (wr_left == 0) { wr_addr = (top->DDRAM_ADDR & 0x1FFFFFF) * 8; wr_left = bc ? bc : 1; }
						uint64_t d = top->DDRAM_DIN; uint8_t be = top->DDRAM_BE;
						if (wr_addr + 8 <= DDR_BYTES) for (int i = 0; i < 8; i++) if (be & (1 << i)) ddr[wr_addr + i] = d >> (8 * i);
						wr_addr += 8; wr_left--;
					}
				}
			}
			if (rise1) {
				c1++;
				// ioctl BIOS download (like hps_io: one word per strobe, honours ioctl_wait)
				top->tb_ioctl_wr = 0;
				if (ld_state == 0 && c1 == 2000) { ld_state = 1; top->tb_ioctl_download = 1; if (getenv("RESETDL")) top->tb_status[0] |= 1; top->tb_ioctl_index = 0; ld_t0 = c1; }
				else if (ld_state == 1) {
					if (ld_pos >= n) { ld_state = 2; top->tb_ioctl_download = 0; top->tb_status[0] &= ~1u; printf("BIOS download done in %llu clk1x\n", (unsigned long long)(c1 - ld_t0)); }
					else if (!top->tb_ioctl_wait && (c1 & 3) == 0) {
						top->tb_ioctl_wr = 1; top->tb_ioctl_addr = ld_pos; top->tb_ioctl_dout = biosbuf[ld_pos] | (biosbuf[ld_pos+1] << 8); ld_pos += 2;
					}
				}
				if ((c1 % 1000000) == 0) { printf("[%5.1f ms] frames=%d last=%dx%d LED_USER=%d LED_DISK=%d nonblack=%llu\n", t / 1e9, frames, maxx, maxy, top->LED_USER, top->LED_DISK, (unsigned long long)pix_nonblack); fflush(stdout); }
			}
			top->eval();
			if (rise2) {
				lfsr = (lfsr >> 1) ^ (-(lfsr & 1u) & 0xB400u);
				top->DDRAM_BUSY = (c1 < 100) || ((lfsr & 7) == 0);
				top->DDRAM_DOUT_READY = 0;
				if (!rdq.empty()) { RdReq &r = rdq.front(); if (r.delay > 0) r.delay--; else {
					uint64_t d; memcpy(&d, ddr + (r.addr % DDR_BYTES), 8); top->DDRAM_DOUT = d; top->DDRAM_DOUT_READY = 1; r.addr += 8; if (--r.beats == 0) rdq.pop_front(); } }
			}
		} else {
			tv += HV; top->tb_clkvid ^= 1; top->eval();
			if (getenv("DUMPLINE") && frames == 3 && fy == 10 && top->tb_clkvid) { static int k = 0; if (k++ < 4000) printf("ce=%d hbl=%d vbl=%d hs=%d ov=%06x DE=%d R=%02x\n", top->tb_ce, top->tb_hbl, top->tb_vbl, top->tb_hs, top->tb_ov, top->VGA_DE, top->VGA_R); }
			if (top->tb_clkvid && top->CE_PIXEL) {
				if (top->VGA_DE) { if (fx < 1024 && fy < 512) { uint8_t *p = frame + (fy*1024+fx)*3; p[0]=top->VGA_R; p[1]=top->VGA_G; p[2]=top->VGA_B; if (p[0]|p[1]|p[2]) pix_nonblack++; } fx++; if (fx > maxx) maxx = fx; }
				if (!top->VGA_HS && last_hs) { if (fx) { fy++; if (fy > maxy) maxy = fy; } fx = 0; }
				if (top->VGA_VS && !last_vs) {
					frames++;
					if (getenv("FRAMEEVERY") && frames % atoi(getenv("FRAMEEVERY")) == 0) {
						char fn[64]; sprintf(fn, "e%04d.ppm", frames); FILE *ff = fopen(fn, "wb"); fprintf(ff, "P6\n1024 512\n255\n"); fwrite(frame, 1, sizeof(frame), ff); fclose(ff);
						printf("saved %s (%dx%d)\n", fn, maxx, maxy); memset(frame, 0, sizeof(frame));
					}
					fy = 0; maxx = 0; maxy = 0;
				}
				last_hs = top->VGA_HS; last_vs = top->VGA_VS;
			}
		}
	}
	printf("end: frames=%d\n", frames);
	top->final(); delete top; return 0;
}
