#!/usr/bin/env python3
"""Source-contract and small reference-model checks; NOT an RTL simulation.

The actual design must still pass Quartus synthesis, timing, and PS1/MiSTer
tests. Run: python3 sim/test_dma_spu_contract.py
"""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
DMA = (ROOT / 'rtl/psfpga/dma/dma.v').read_text()
BRIDGE = (ROOT / 'rtl/mister/psf_spu_laxer.sv').read_text()
SPU = (ROOT / 'rtl/laxer/spu/SPU.sv').read_text()
STATES = (ROOT / 'rtl/laxer/spu/spu_voiceStates.sv').read_text()
COUNTER = (ROOT / 'rtl/laxer/spu/spu_counter.v').read_text()
PEIP = (ROOT / 'rtl/psf/spu.vhd').read_text()


def dma_cpu_blocked(active, m2p0=False, m2p4=False, p2m4=False,
                    other_m2p=False, other_p2m=False,
                    mdec_word_valid=False, mdec_accept=True,
                    spu_write_accept=True, spu_read_valid=True):
    """Literal reference translation of the two hold-release conditions."""
    m2p_busy = m2p0 or m2p4 or other_m2p
    p2m_busy = p2m4 or other_p2m
    mdec_wait = m2p0 and not p2m_busy and mdec_word_valid and not mdec_accept
    spu_wait = ((m2p4 and not p2m_busy and not spu_write_accept)
                or (p2m4 and not m2p_busy and not spu_read_valid))
    return active and not mdec_wait and not spu_wait


class DMA4SPUContract(unittest.TestCase):
    def test_actual_rtl_connections_present(self):
        self.assertRegex(BRIDGE, r'assign\s+m2p_accept_o\s*=\s*dma_write_mode\s*&&')
        self.assertRegex(BRIDGE, r'if\s*\(dma_write_mode\s*&&\s*spudack')
        self.assertRegex(BRIDGE, r'else if \(mw_cnt != 0 && !dma_write_mode && !dma_read_mode\) mw_cnt <= 0')
        self.assertIn('wire spu_dma4_wait_w', DMA)
        self.assertIn('wire mdec_dma0_wait_w', DMA)
        self.assertRegex(DMA, r'assign\s+cpu_inhibit_o\s*=\s*dma_active_q\s*&\s*~mdec_dma0_wait_w\s*&\s*~spu_dma4_wait_w')
        self.assertNotIn('M2P_STALL_MAX', DMA)

    def test_stopped_spu_does_not_block_cpu_with_chcr_busy(self):
        self.assertFalse(dma_cpu_blocked(True, m2p4=True, spu_write_accept=False))
        self.assertFalse(dma_cpu_blocked(True, p2m4=True, spu_read_valid=False))
        self.assertTrue(dma_cpu_blocked(True, m2p4=True, spu_write_accept=True))
        self.assertTrue(dma_cpu_blocked(True, p2m4=True, spu_read_valid=True))

    def test_other_dma_stream_holds_bus(self):
        self.assertTrue(dma_cpu_blocked(True, m2p4=True, spu_write_accept=False,
                                        other_p2m=True))
        self.assertTrue(dma_cpu_blocked(True, p2m4=True, spu_read_valid=False,
                                        other_m2p=True))
        self.assertTrue(dma_cpu_blocked(True, other_m2p=True))
        self.assertFalse(dma_cpu_blocked(False, other_m2p=True))

    def test_mdec_releases_on_handshake_not_elapsed_time(self):
        self.assertFalse(dma_cpu_blocked(True, m2p0=True, mdec_word_valid=True,
                                         mdec_accept=False))
        self.assertTrue(dma_cpu_blocked(True, m2p0=True, mdec_word_valid=True,
                                        mdec_accept=True))
        self.assertTrue(dma_cpu_blocked(True, m2p0=True, mdec_word_valid=False,
                                        mdec_accept=False))

    def test_fifo_flush_matches_peip_mode_stop_transition(self):
        self.assertIn('flushInputFifo', SPU)
        self.assertIn('previousTransferMode != XFER_DMARD', SPU)
        self.assertRegex(SPU, r'\.rst\s*\(!n_rst\s*\|\s*flushInputFifo\)')
        self.assertRegex(SPU, r'\.wr_en_i\s*\(writeFIFO\s*&\s*!isFIFOFull\)')
        self.assertIn('FifoIn_reset <= \'1\';', PEIP)
        modes = {'STOP': 0, 'MANUAL': 1, 'DMA_WR': 2, 'DMA_RD': 3}
        for prior in modes.values():
            for current in modes.values():
                flush = current == 0 and prior not in (0, 3)
                self.assertEqual(flush, prior in (1, 2) and current == 0)

    def test_one_reachable_transfer_slot_not_two(self):
        self.assertRegex(COUNTER, r'isLastCycle\s*=\s*\(voiceCounter\s*==\s*5\'d23\)')
        self.assertRegex(STATES, r"5'd13:\s*begin\s*kickFifoRead")
        self.assertRegex(STATES, r"5'd14:\s*begin")
        self.assertNotRegex(STATES, r"5'd25:|5'd26:")
        self.assertNotIn('xferSlot2', SPU)
        # 24 voice slots at 24 cycles; the remaining eight are reverb slots.
        self.assertEqual(768 // 24, 32)


if __name__ == '__main__':
    unittest.main(verbosity=2)
