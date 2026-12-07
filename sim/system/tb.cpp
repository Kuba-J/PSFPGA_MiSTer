// Verilator system testbench for psf_core (PS-FPGA + PSX_MiSTer devices on MiSTer DDR3)
//  - clk2x half period = 1 step, clk1x = clk2x / 2, clkvid = clk2x
//  - DDR3 model: Avalon-MM 64 bit, random BUSY, fixed read latency
//  - BIOS image (test program) is preloaded into DDR at 0x1C00000
//  - result area in main RAM is checked when the program writes the done marker
#include "Vpsf_core.h"
#include "verilated.h"
#include "verilated_vcd_c.h"
#include "Vpsf_core__Syms.h"
#include "Vpsf_core___024root.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <deque>
#include <vector>
#include <string>

static const uint32_t DDR_BYTES = 64u << 20;
static uint8_t *ddr;

struct RdReq { uint32_t addr; int beats; int delay; };

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	const char *bios = argc > 1 ? argv[1] : "test.bin";
	uint64_t max_cyc = argc > 2 ? strtoull(argv[2], 0, 0) : 4000000ull;   // clk1x cycles
	uint16_t joy = argc > 3 ? strtoul(argv[3], 0, 0) : 0x0210;            // Start + Up... bits

	ddr = (uint8_t*)calloc(DDR_BYTES, 1);
	FILE *f = fopen(bios, "rb");
	if (!f) { printf("cannot open %s\n", bios); return 1; }
	static uint8_t biosbuf[512 * 1024];
	size_t n = fread(biosbuf, 1, sizeof(biosbuf), f); fclose(f);
	const bool loadbios = getenv("LOADBIOS") != nullptr;   // load through ld_wr like hps_io ioctl
	if (!loadbios) memcpy(ddr + 0x1C00000, biosbuf, n);
	size_t ld_pos = 0; int ld_gap = 0; uint64_t ld_done_at = 0;
	printf("BIOS image %zu bytes\n", n);
	// fill VRAM with a pattern so reads of unwritten areas are visible
	for (int i = 0; i < 1024 * 1024; i += 2) { ddr[0x3000000 + i] = 0x11; ddr[0x3000000 + i + 1] = 0x22; }

	Vpsf_core *top = new Vpsf_core;
	VerilatedVcdC *tfp = nullptr;
	uint64_t trace_start = getenv("TRACE_START") ? strtoull(getenv("TRACE_START"),0,0) : ~0ull;
	uint64_t trace_len   = getenv("TRACE_LEN") ? strtoull(getenv("TRACE_LEN"),0,0) : 20000;
	Verilated::traceEverOn(true);
	top->clk1x = 0; top->clk2x = 0; top->clkvid = 0; top->clk3x = 0;
	uint64_t u3 = 0;
	top->reset = 1; top->cpu_enable = 0;
	top->pal60 = 0; top->reverbOff = 0; top->fixedVBlank = 0; top->hCrop = 0; top->fastCD = 0;
	top->ld_wr = 0; top->ld_addr = 0; top->ld_data = 0;
	top->joy1 = joy; top->joy2 = 0; top->pad1_on = 1; top->pad2_on = 1; top->pad1_ds = getenv("PADDS") ? 1 : 0; top->pad2_ds = 0; top->joy1_l = 0x7F80; top->joy1_r = 0; top->joy2_l = 0; top->joy2_r = 0;
	// memory card 1: HPS slot model with a 128KB image (pattern), loaded at start
	static uint8_t mcfile[131072]; for (int i = 0; i < 131072; i++) mcfile[i] = (uint8_t)(i * 7 + (i >> 7));
	top->mc_available = 0; top->mc_mounted = 0; top->mc_load = 0; top->mc_save = 0; top->mc_sd_ack = 0; top->mc_sd_buff_wr = 0;
	int mc_st = 0, mc_i = 0, mc_wait = 0, mc_lba = 0; uint64_t mc_pend_at = 0; bool mc_saved = false; int mc_dly[3] = {0,0,0};
	top->hasCD = getenv("NOCD") ? 0 : 1; top->LIDopen = 0; top->region = 0;
	top->cd_hps_ack = 0; top->cd_hps_write = 0; top->cd_hps_data = 0;
	top->trackinfo_data = 0; top->trackinfo_addr = 0; top->trackinfo_write = 0;
	top->DDRAM_BUSY = 0; top->DDRAM_DOUT_READY = 0; top->DDRAM_DOUT = 0;

	std::deque<RdReq> rdq;
	int wr_beats_left = 0; uint32_t wr_addr = 0;
	uint64_t step = 0, cyc1x = 0;
	uint32_t lfsr = 0xACE1;
	int64_t snd_sum = 0; int snd_max = 0;
	uint64_t ddr_rd = 0, ddr_wr = 0;
	int vblank_cnt = 0, last_vb = 0;
	int hs_cnt = 0;
	bool done = false;
	// ---- CD (HPS) emulation: one data track, raw 2352 byte sectors generated on the fly
	int cd_state = 0, cd_wait = 0, cd_idx = 0; uint32_t cd_lba = 0; static uint8_t sector[2352];
	auto bcd = [](int v){ return (uint8_t)(((v/10)<<4) | (v%10)); };
	auto make_sector = [&](uint32_t lba){
		memset(sector, 0, sizeof(sector));
		sector[0] = 0; for (int i = 1; i < 11; i++) sector[i] = 0xFF; sector[11] = 0;
		uint32_t a = lba;   // absolute LBA incl. 2s pregap
		sector[12] = bcd(a / 4500); sector[13] = bcd((a / 75) % 60); sector[14] = bcd(a % 75); sector[15] = 2;
		sector[16] = 0; sector[17] = 0; sector[18] = 8; sector[19] = 0; sector[20] = 0; sector[21] = 0; sector[22] = 8; sector[23] = 0;
		for (int i = 0; i < 2048; i++) sector[24 + i] = (uint8_t)((lba - 150) * 7 + i);
	};
	int cd_reqs = 0;
	// track info (format of cd_top.vhd): header, total time, flags, then 4 words per track
	uint32_t tinfo[8] = { 0x0101, 0, 0x0000 | (0x10 << 0) | (0x01 << 8), 0, 0, 4499, 0x000002, 0 };
	static uint8_t frame[640*480*3]; int fx=0, fy=0, frames=0, last_hb=1, last_vbv=1, maxx=0, maxy=0;
	const char *capfile = "frame.ppm";

	while (!Verilated::gotFinish() && cyc1x < max_cyc && !done) {
		// ---- rising edge of clk2x (and maybe clk1x) : prepare DDR inputs before edge
		bool rise1x = (step % 4) == 0;
		top->clk2x = 1; top->clkvid = 1;
		top->clk3x = ((u3 % 4) == 0);   // [clk3x] 12 time units per clk1x: clk2x period 6, clk3x period 4
		if (rise1x) top->clk1x = 1;

		// DDR model is evaluated on the clk2x rising edge using the outputs before the edge
		bool busy = top->DDRAM_BUSY;
		// ---- Avalon protocol checker
		{
			static bool p_req = false; static uint32_t p_addr; static int p_bc, p_rd, p_we; static uint64_t errs = 0;
			int rd = top->DDRAM_RD, we = top->DDRAM_WE, bc = top->DDRAM_BURSTCNT; uint32_t ad = top->DDRAM_ADDR;
			auto err = [&](const char *m){ if (errs++ < 20) printf("AVALON ERROR @%llu: %s rd=%d we=%d bc=%d addr=%08x\n", (unsigned long long)cyc1x, m, rd, we, bc, ad); };
			if ((rd || we) && (bc == 0 || bc > 128)) err("burstcount 0 or >128");
			if (rd && we) err("rd and we together");
			if ((ad >> 25) != 3 && (rd || we)) err("address outside core window");
			if (p_req) { if (rd != p_rd || we != p_we || (wr_beats_left == 0 && (ad != p_addr || bc != p_bc))) err("command changed while busy"); }
			if (wr_beats_left > 0 && rd) err("read inside write burst");
			p_req = busy && (rd || we); p_addr = ad; p_bc = bc; p_rd = rd; p_we = we;
		}
		if (!busy) {
			if (top->DDRAM_RD) {
				uint32_t a = (top->DDRAM_ADDR & 0x1FFFFFF) * 8;
				rdq.push_back({a, top->DDRAM_BURSTCNT ? top->DDRAM_BURSTCNT : 1, 12});
				if (getenv("WATCHW") && a <= strtoul(getenv("WATCHW"),0,16) && a + 8*(top->DDRAM_BURSTCNT?top->DDRAM_BURSTCNT:1) > strtoul(getenv("WATCHW"),0,16)) printf("DDRR %06x x%d @%llu\n", a, top->DDRAM_BURSTCNT, (unsigned long long)cyc1x);
				ddr_rd++;
			}
			if (top->DDRAM_WE) {
				uint32_t a;
				if (wr_beats_left == 0) { a = (top->DDRAM_ADDR & 0x1FFFFFF) * 8; wr_beats_left = top->DDRAM_BURSTCNT ? top->DDRAM_BURSTCNT : 1; wr_addr = a; }
				a = wr_addr;
				uint64_t d = top->DDRAM_DIN; uint8_t be = top->DDRAM_BE;
				if (a + 8 <= DDR_BYTES) for (int i = 0; i < 8; i++) if (be & (1 << i)) ddr[a + i] = (d >> (8 * i)) & 0xFF;
				if (getenv("WATCHW") && a >= strtoul(getenv("WATCHW"),0,16) && a < strtoul(getenv("WATCHW"),0,16) + 32) printf("DDRW %06x = %016llx be %02x @%llu\n", a, (unsigned long long)d, be, (unsigned long long)cyc1x);
				wr_addr += 8; wr_beats_left--; ddr_wr++;
			}
		}
		top->eval();
		// video capture (clkvid == clk2x)
		if (top->video_ce) {
			if (!top->video_hblank && !top->video_vblank) {
				if (fx < 640 && fy < 480 && (frames >= 2 || getenv("FRAMEEVERY"))) { uint8_t *p = frame + (fy*640+fx)*3; p[0]=top->video_r; p[1]=top->video_g; p[2]=top->video_b; }
				fx++; if (fx > maxx) maxx = fx;
			}
			if (top->video_hblank && !last_hb) { if (fx) fy++; if (fy > maxy) maxy = fy; fx = 0; }
			if (top->video_vblank && !last_vbv) { if (getenv("VRAMEVERY") && frames > 0 && frames % atoi(getenv("VRAMEVERY")) == 0) { char fn[64]; sprintf(fn, "v%04d.ppm", frames); FILE *pf=fopen(fn,"wb"); fprintf(pf,"P6\n1024 512\n255\n"); for (int y=0;y<512;y++) for (int x=0;x<1024;x++){ uint16_t p; memcpy(&p, ddr+0x3000000+y*2048+x*2, 2); uint8_t rgb[3]={(uint8_t)((p&31)<<3),(uint8_t)(((p>>5)&31)<<3),(uint8_t)(((p>>10)&31)<<3)}; fwrite(rgb,1,3,pf);} fclose(pf); printf("saved %s\n", fn); } if (getenv("FRAMEEVERY") && frames > 0 && frames % atoi(getenv("FRAMEEVERY")) == 0) { char fn[64]; sprintf(fn, "f%04d.ppm", frames); FILE *ff=fopen(fn,"wb"); fprintf(ff,"P6\n640 480\n255\n"); fwrite(frame,1,sizeof(frame),ff); fclose(ff); printf("saved %s (%dx%d)\n", fn, maxx, maxy); memset(frame,0,sizeof(frame)); } if (frames == 2) { FILE *ff=fopen(capfile,"wb"); fprintf(ff,"P6\n640 480\n255\n"); fwrite(frame,1,sizeof(frame),ff); fclose(ff); printf("captured frame %dx%d\n", maxx, maxy); } frames++; fy = 0; maxx = 0; maxy = 0; }
			last_hb = top->video_hblank; last_vbv = top->video_vblank;
		}

		// ---- after edge: drive DDR outputs for next cycle
		lfsr = (lfsr >> 1) ^ (-(lfsr & 1u) & 0xB400u);
		{ static int longb = 0; if (getenv("BUSYLONG") && longb == 0 && (lfsr & 0x3FF) == 5) longb = 300; if (longb) longb--;
		top->DDRAM_BUSY = ((lfsr & 7) == 0) || cyc1x < 60 || longb;   // ~12% busy, busy after power-up, optional long stalls
		}
		top->DDRAM_DOUT_READY = 0;
		if (!rdq.empty()) {
			RdReq &r = rdq.front();
			if (r.delay > 0) r.delay--;
			else {
				uint64_t d = 0; memcpy(&d, ddr + (r.addr % DDR_BYTES), 8);
				top->DDRAM_DOUT = d; top->DDRAM_DOUT_READY = 1;
				r.addr += 8; if (--r.beats == 0) rdq.pop_front();
			}
		}
		if (rise1x) {
			cyc1x++;
			if (getenv("PCWATCH")) { static uint64_t lastp = 0; static uint32_t lo = strtoul(getenv("PCWATCH"),0,16); uint32_t pc = top->rootp->vlSymsp->TOP__psf_core__u_psf__u_cpu__u_cpu__u_fetch.pc_f_q;
				if (pc >= lo && pc < lo + 0x100 && cyc1x - lastp > 20000) { lastp = cyc1x; printf("PCWATCH %08x @%llu\n", pc, (unsigned long long)cyc1x); } }
			if (cyc1x >= 40 && cyc1x < 40 + 2*8) { int i = (cyc1x - 40) / 2; top->trackinfo_write = ((cyc1x - 40) & 1) == 0; top->trackinfo_addr = i; top->trackinfo_data = tinfo[i]; }
			else top->trackinfo_write = 0;
			// HPS sector service (like Main_MiSTer / PSX_MiSTer testbench)
			top->cd_hps_ack = 0; top->cd_hps_write = 0;
			if (cd_state == 0 && top->cd_hps_req) { cd_state = 1; cd_wait = 100; cd_lba = top->cd_hps_lba; cd_reqs++; printf("CD req lba=%08x @%llu\n", cd_lba, (unsigned long long)cyc1x); }
			else if (cd_state == 1) { if (--cd_wait == 0) { top->cd_hps_ack = 1; cd_state = 4; cd_idx = 0; make_sector(cd_lba); } }
			else if (cd_state == 4) { cd_state = 2; }
			else if (cd_state == 2) { top->cd_hps_write = 1; top->cd_hps_data = sector[cd_idx*2] | (sector[cd_idx*2+1] << 8); if (++cd_idx == 1176) cd_state = 3; }
			else if (cd_state == 3) { cd_state = 0; }
			// ---- memory card HPS slot model
			top->mc_load = (cyc1x == 25); if (cyc1x == 25) top->mc_mounted = 1;
			top->mc_sd_buff_wr = 0;
			if (mc_dly[0] >= 0 && mc_st == 6) { }
			if (mc_st == 0) {
				if (top->mc_sd_rd) { mc_st = 1; mc_lba = top->mc_sd_lba; mc_wait = 30; }
				else if (top->mc_sd_wr) { mc_st = 4; mc_lba = top->mc_sd_lba; mc_wait = 30; }
			} else if (mc_st == 1) { if (--mc_wait == 0) { top->mc_sd_ack = 1; mc_st = 2; mc_i = 0; } }
			else if (mc_st == 2) { top->mc_sd_buff_wr = 1; top->mc_sd_buff_addr = mc_i; top->mc_sd_buff_dout = mcfile[mc_lba*1024 + mc_i*2] | (mcfile[mc_lba*1024 + mc_i*2 + 1] << 8); if (++mc_i == 512) mc_st = 3; }
			else if (mc_st == 3) { top->mc_sd_ack = 0; mc_st = 0; if (mc_lba == 127 && !top->mc_available) { printf("MC loaded @%llu\n", (unsigned long long)cyc1x); } }
			else if (mc_st == 4) { if (--mc_wait == 0) { top->mc_sd_ack = 1; mc_st = 5; mc_i = 0; } }
			else if (mc_st == 5) {  // like hps_io: address held, data sampled 4 clk1x later, then next address
				int w_i = mc_i >> 2;
				top->mc_sd_buff_addr = w_i;
				if ((mc_i & 3) == 3) { uint16_t w = top->mc_sd_buff_din; mcfile[mc_lba*1024 + w_i*2] = w & 0xFF; mcfile[mc_lba*1024 + w_i*2 + 1] = w >> 8; }
				if (++mc_i == 2048) { top->mc_sd_ack = 0; mc_st = 0; } }
			top->mc_available = top->mc_loaded;
			top->mc_save = 0;
			if (top->mc_pending && !mc_pend_at) mc_pend_at = cyc1x;
			if (mc_pend_at && cyc1x == mc_pend_at + 200000) { top->mc_save = 1; printf("MC save requested @%llu\n", (unsigned long long)cyc1x); }
			if (mc_pend_at && !mc_saved && cyc1x > mc_pend_at + 200010 && !top->mc_saving) {
				mc_saved = true; int diff = 0;
				for (int i = 0; i < 131072; i++) if (mcfile[i] != ddr[0x3480000 + i]) diff++;
				printf("MC saved @%llu, file vs DDR differences: %d\n", (unsigned long long)cyc1x, diff);
				printf("MC sector 5: %02x %02x %02x %02x .. %02x\n", mcfile[640], mcfile[641], mcfile[642], mcfile[643], mcfile[767]);
			}
			if (cyc1x == 20) top->reset = 0;
			if (!loadbios) { if (cyc1x == 30) top->cpu_enable = 1; }
			else {
				top->ld_wr = 0;
				if (getenv("RESETDL") && !ld_done_at) top->reset = (cyc1x > 100);   // Main holds status[0] while loading
				if (!ld_done_at && cyc1x > 100) {
					if (ld_pos >= n) { ld_done_at = cyc1x; printf("BIOS loaded through ld_wr @%llu\n", (unsigned long long)cyc1x); top->reset = 1; }
					else if (ld_gap) ld_gap--;
					else if (!top->ld_busy) {
						top->ld_wr = 1; top->ld_addr = 0x1C00000 + ld_pos; top->ld_data = biosbuf[ld_pos] | (biosbuf[ld_pos+1] << 8);
						ld_pos += 2; ld_gap = getenv("LDGAP") ? atoi(getenv("LDGAP")) : 1;
					}
				}
				if (ld_done_at && cyc1x == ld_done_at + 200) { top->reset = 0; top->cpu_enable = 1; }
				if (ld_done_at && cyc1x == ld_done_at + 260) {
					int bad = 0; for (size_t i = 0; i < n; i++) if (ddr[0x1C00000 + i] != biosbuf[i]) { if (bad < 8) printf("  bad @%zx ddr=%02x exp=%02x\n", i, ddr[0x1C00000+i], biosbuf[i]); bad++; }
					printf("BIOS compare in DDR: %d bad bytes\n", bad);
					top->reset = 0; top->cpu_enable = 1;
				}
			}
			int l = (int16_t)top->sound_out_left; if (abs(l) > snd_max) snd_max = abs(l);
			if (top->video_vblank != last_vb) { if (top->video_vblank) vblank_cnt++; last_vb = top->video_vblank; }
			// done marker written by test program
			uint32_t m; memcpy(&m, ddr + 0x1000, 4);
			static uint64_t done_at = 0;
			if (m == 0xD0D0CAFE && !done_at) done_at = cyc1x;
			if (done_at && cyc1x > done_at + 50000 && frames > 2 && (!mc_pend_at || mc_saved)) done = true;
		}
		top->eval();

		if (tfp == nullptr && cyc1x >= trace_start) { tfp = new VerilatedVcdC; top->trace(tfp, 3); tfp->open("trace.vcd"); }
		if (tfp && cyc1x > trace_start + trace_len) { tfp->close(); delete tfp; tfp = nullptr; trace_start = ~0ull; }
		if (tfp) tfp->dump(step*10+5);
		top->clk3x = (((u3 + 2) % 4) == 0); top->eval();       // clk3x edge at +2 units
		// ---- falling edge
		top->clk2x = 0; top->clkvid = 0;
		if ((step % 4) == 2) top->clk1x = 0;
		top->eval();
		if (tfp) tfp->dump(step*10+10);
		top->clk3x = (((u3 + 4) % 4) == 0); top->eval();       // clk3x edge at +4 units
		u3 += 6;
		step += 2;

		if (rise1x && (cyc1x % 200000) == 0) {
			uint32_t prog; memcpy(&prog, ddr + 0x1004, 4);
			printf("[%8llu] pc=%08x progress=%08x ddr rd=%llu wr=%llu vblanks=%d sndmax=%d\n", (unsigned long long)cyc1x, top->rootp->vlSymsp->TOP__psf_core__u_psf__u_cpu__u_cpu__u_fetch.pc_f_q, prog,
			       (unsigned long long)ddr_rd, (unsigned long long)ddr_wr, vblank_cnt, snd_max);
			fflush(stdout);
		}
	}

	if (getenv("DUMPADDR")) { uint32_t a = strtoul(getenv("DUMPADDR"),0,16) & 0x1FFFFF; int nw = getenv("DUMPN") ? atoi(getenv("DUMPN")) : 64; for (int i = 0; i < nw; i++) { uint32_t w; memcpy(&w, ddr + a + 4*i, 4); printf("%08x%s", w, (i%8==7)?"\n":" "); } }
	printf("cd sector requests: %d\n", cd_reqs);
	printf("finished after %llu clk1x cycles, done=%d, vblanks=%d, sound max=%d\n", (unsigned long long)cyc1x, done, vblank_cnt, snd_max);
	// dump result area
	uint32_t *res = (uint32_t*)(ddr + 0x1000);
	for (int i = 0; i < 80; i++) { printf("res[%2d]=%08x%s", i, res[i], (i % 4 == 3) ? "\n" : "  "); }
	{ uint32_t *sp=(uint32_t*)(ddr+0x3401000); printf("SPU RAM @0x1000:\n"); for(int i=0;i<64;i++) printf("%08x%s", sp[i], (i%8==7)?"\n":" "); }
	// dump VRAM to ppm (1024x512 15 bit)
	FILE *pf = fopen("vram.ppm", "wb");
	fprintf(pf, "P6\n1024 512\n255\n");
	for (int y = 0; y < 512; y++) for (int x = 0; x < 1024; x++) {
		uint16_t p; memcpy(&p, ddr + 0x3000000 + y * 2048 + x * 2, 2);
		uint8_t rgb[3] = { (uint8_t)((p & 31) << 3), (uint8_t)(((p >> 5) & 31) << 3), (uint8_t)(((p >> 10) & 31) << 3) };
		fwrite(rgb, 1, 3, pf);
	}
	fclose(pf);
	top->final();
	delete top;
	return done ? 0 : 2;
}
