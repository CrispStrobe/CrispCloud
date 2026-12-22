# SPDX-License-Identifier: MPL-2.0
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
REFERENCE = ROOT / 'test/fixtures/code_pages/windows-ansi.json'
# Windows defines this byte; Python's table (Unicode.org, 1998) predates it.
WINDOWS_ADDITIONS = {(1255, 0xCA): 0x05BA}


class CodePageReferenceTest(unittest.TestCase):
    def test_reference_matches_python_codecs_and_windows_rules(self):
        reference = json.loads(REFERENCE.read_text(encoding='utf-8'))
        self.assertEqual(0x80, reference['firstByte'])
        tables = reference['codePages']
        self.assertEqual({'874', '1250', '1251', '1252', '1253', '1254', '1255', '1256',
                          '1257', '1258'}, set(tables))
        for name, high in tables.items():
            code_page = int(name)
            self.assertEqual(128, len(high), name)
            for byte, value in zip(range(0x80, 0x100), high):
                try:
                    expected = ord(bytes([byte]).decode(f'cp{code_page}'))
                except UnicodeDecodeError:
                    # Undefined: Windows passes 0x80-0x9F through as C1
                    # controls and refuses the rest.
                    expected = WINDOWS_ADDITIONS.get(
                        (code_page, byte), byte if byte < 0xA0 else None)
                self.assertEqual(expected, value, f'cp{code_page} 0x{byte:02X}')


if __name__ == '__main__':
    unittest.main()
