"""Golden-corpus round-trip tests for the gfx1100 (RDNA3) ISA codec.

Every record in golden.jsonl was captured from llvm-mc -mcpu=gfx1100.  The
test decodes each machine word, re-encodes the disassembly, and requires the
bytes to match exactly.  A few hand-picked instructions outside the corpus
are checked against known machine words as well.
"""
import unittest
from pathlib import Path

import isa

GOLDEN = Path(__file__).parent / 'golden.jsonl'


class GoldenRoundTripTests(unittest.TestCase):
    def test_full_corpus_round_trips(self):
        report = isa.verify_golden(str(GOLDEN))
        self.assertEqual(report['fail'], 0, msg='\n'.join(
            f'{c}: {m}' for c, m in report['failures'][:10]))
        self.assertEqual(report['ok'], report['total'])
        self.assertGreaterEqual(report['total'], 192)

    def test_corpus_covers_every_format(self):
        formats = set()
        for rec in isa.load_golden(str(GOLDEN)):
            words = isa._golden_words(rec)
            lsw = words[0]
            if (lsw >> 28) & 0xF == 0xB:
                top5 = (lsw >> 23) & 0x1F
                formats.add({0x1D: 'SOP1', 0x1E: 'SOPC', 0x1F: 'SOPP'}.get(top5, 'SOPK'))
            elif (lsw >> 30) & 0x3 == 0b10:
                formats.add('SOP2')
            elif (lsw >> 26) & 0x3F == 0x35:
                formats.add('VOP3')
            elif (lsw >> 24) & 0xFF == 0xCC:
                formats.add('VOP3P')
            elif (lsw >> 25) & 0x7F == 0x3F:
                formats.add('VOP1')
            elif (lsw >> 25) & 0x7F == 0x3E:
                formats.add('VOPC')
            elif lsw >> 31 == 0:
                formats.add('VOP2')
            elif (lsw >> 26) & 0x3F == 0x36:
                formats.add('DS')
            elif (lsw >> 26) & 0x3F == 0x38:
                formats.add('MUBUF')
            elif (lsw >> 26) & 0x3F == 0x37:
                formats.add('FLAT')
            elif (lsw >> 26) & 0x3F == 0x3D:
                formats.add('SMEM')
        self.assertEqual(formats, {'SOP1', 'SOP2', 'SOPC', 'SOPK', 'SOPP',
                                   'SMEM', 'VOP1', 'VOP2', 'VOP3', 'VOP3P',
                                   'VOPC', 'DS', 'MUBUF', 'FLAT'})


class KnownWordTests(unittest.TestCase):
    """Instructions outside the corpus, checked against hand-verified words."""

    def test_encode_decode_spot_checks(self):
        cases = [
            ('s_cbranch_scc1 8', bytes.fromhex('0800a2bf')),
            ('s_barrier', bytes.fromhex('0000bdbf')),
            ('v_cvt_f32_f16_e32 v0, v1', bytes.fromhex('0117007e')),
        ]
        for text, expected in cases:
            with self.subTest(text):
                self.assertEqual(isa.encode(text), expected)
                words = [int.from_bytes(expected[i * 4:(i + 1) * 4], 'little')
                         for i in range(len(expected) // 4)]
                self.assertEqual(isa.decode(words), text)

    def test_literal_constants_use_second_word(self):
        # SOP1 literal: src field 255, value in the following word.
        self.assertEqual(isa.encode('s_mov_b32 s0, 0x1234'),
                         bytes.fromhex('ff0080be34120000'))
        # VOP1 literal.
        self.assertEqual(isa.encode('v_mov_b32_e32 v0, 0x12345678'),
                         bytes.fromhex('ff02007e78563412'))

    def test_unknown_mnemonic_rejected(self):
        with self.assertRaises(ValueError):
            isa.encode('not_an_instruction v0')


if __name__ == '__main__':
    unittest.main()