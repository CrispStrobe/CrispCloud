# SPDX-License-Identifier: MPL-2.0
"""Writes the reference for the Windows ANSI code-page tables used to decode
8-bit Word 6/95 text (test/fixtures/code_pages/windows-ansi.json).

Run on Windows: every byte 0x80-0xFF is decoded with the operating system's
MultiByteToWideChar (codecs.code_page_decode) and cross-checked against
Python's portable codecs. A byte Windows refuses is recorded as null. Windows
maps the bytes 0x80-0x9F a code page leaves undefined to the C1 control of the
same value; tool/fidelity/test_code_page_reference.py checks the result
against the portable codecs on any platform.
"""
import codecs
import ctypes
import json
from pathlib import Path
import platform
import sys

CODE_PAGES = [874, 1250, 1251, 1252, 1253, 1254, 1255, 1256, 1257, 1258]
OUTPUT = Path(__file__).resolve().parents[1] / 'test/fixtures/code_pages/windows-ansi.json'


def windows(code_page, byte):
    try:
        text = codecs.code_page_decode(code_page, bytes([byte]), 'strict', True)[0]
    except UnicodeDecodeError:
        return None
    if len(text) != 1:
        raise SystemExit(f'cp{code_page} 0x{byte:02X} decodes to {text!r}')
    return ord(text)


def locale_code_pages():
    kernel = ctypes.windll.kernel32
    buffer = ctypes.create_unicode_buffer(16)
    result = {}
    for sublanguage in range(1, 0x40):
        for primary in range(1, 0x80):
            lcid = sublanguage << 10 | primary
            if kernel.GetLocaleInfoW(lcid, 0x1004, buffer, len(buffer)):
                result[lcid] = int(buffer.value)
    return dict(sorted(result.items()))


def main():
    if sys.platform != 'win32':
        raise SystemExit('Run on Windows: the reference uses MultiByteToWideChar.')
    tables = {}
    for code_page in CODE_PAGES:
        high = [windows(code_page, byte) for byte in range(0x80, 0x100)]
        for byte, value in zip(range(0x80, 0x100), high):
            try:
                portable = ord(bytes([byte]).decode(f'cp{code_page}'))
            except UnicodeDecodeError:
                continue
            if portable != value:
                raise SystemExit(f'cp{code_page} 0x{byte:02X}: Windows {value} != Python {portable}')
        tables[str(code_page)] = high
    rows = ',\n'.join(f'  "{code_page}": {json.dumps(high)}'
                      for code_page, high in tables.items())
    OUTPUT.write_text(
        '{\n'
        ' "source": "Windows MultiByteToWideChar (codecs.code_page_decode, '
        'cross-checked with Python codecs) and GetLocaleInfoW",\n'
        f' "windowsVersion": "{platform.version()}",\n'
        f' "pythonVersion": "{sys.version.split()[0]}",\n'
        ' "firstByte": 128,\n'
        f' "codePages": {{\n{rows}\n }},\n'
        f' "localeAnsiCodePages": {json.dumps({str(k): v for k, v in locale_code_pages().items()})}\n'
        '}\n', encoding='utf-8')


if __name__ == '__main__':
    main()
