#!/usr/bin/env python3
"""Windows PowerShell 5.1 reads a script without a byte order mark as ANSI, so every
PowerShell file must stay plain ASCII."""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


class WindowsEncodingTest(unittest.TestCase):
    def test_powershell_files_are_plain_ascii(self):
        for path in sorted(ROOT.rglob('*.ps1')):
            for number, line in enumerate(path.read_bytes().split(b'\n'), 1):
                with self.subTest(file=str(path.relative_to(ROOT)), line=number):
                    self.assertTrue(line.isascii(), line.decode('utf-8', 'replace'))


if __name__ == '__main__':
    unittest.main()
