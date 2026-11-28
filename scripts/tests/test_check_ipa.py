import importlib.util
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile


SPEC = importlib.util.spec_from_file_location('check_ipa', Path(__file__).resolve().parents[1] / 'check_ipa.py')
checker = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(checker)


class IPATests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = self.root / 'Products/Applications/Mural.app'
        resources = self.app / 'zh-Hans.lproj'
        resources.mkdir(parents=True)
        self.ipa = self.root / 'Mural-unsigned.ipa'
        self.binary = b'fake device app'
        self.asset = b'hello' * 220_000
        (self.app / 'Mural').write_bytes(self.binary)
        (self.app / 'Mural').chmod(0o755)
        (resources / 'test.txt').write_bytes(self.asset)
        self.rows = [
            ('Payload/', b'', stat.S_IFDIR | 0o755),
            (checker.APP, b'', self.app.stat().st_mode),
            (checker.APP + 'Mural', self.binary, (self.app / 'Mural').stat().st_mode | stat.S_IXUSR),
            (checker.APP + 'zh-Hans.lproj/', b'', resources.stat().st_mode),
            (checker.APP + 'zh-Hans.lproj/test.txt', self.asset, (resources / 'test.txt').stat().st_mode),
        ]

    def write_package(self, rows):
        with zipfile.ZipFile(self.ipa, 'w') as package:
            for name, data, mode in rows:
                entry = zipfile.ZipInfo(name)
                entry.create_system = 3
                entry.external_attr = mode << 16
                package.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED)

    def test_compressed_payload_matches_without_extraction(self):
        self.write_package(reversed(self.rows))
        checker.verify_ipa(self.ipa, self.root)
        self.assertFalse((self.root / 'Payload').exists())

    def test_valid_zip_crc_is_not_proof_of_matching_bytes(self):
        name, data, mode = self.rows[-1]
        self.write_package(self.rows[:-1] + [(name, data[:-1] + b'!', mode)])
        with zipfile.ZipFile(self.ipa) as package:
            self.assertIsNone(package.testzip())
        with self.assertRaisesRegex(ValueError, 'contents differ'):
            checker.verify_ipa(self.ipa, self.root)

    def test_rejects_missing_extra_duplicate_or_retyped_entries(self):
        name, data, mode = self.rows[-1]
        cases = [self.rows[:-1], self.rows + [('symbols/Mural.dSYM', data, mode)],
                 self.rows + [self.rows[-1]], self.rows[:-1] + [(name, data, stat.S_IFLNK | 0o777)]]
        for index, rows in enumerate(cases):
            with self.subTest(index=index), warnings.catch_warnings():
                warnings.filterwarnings('ignore', message='Duplicate name:')
                self.write_package(rows)
                with self.assertRaises(ValueError):
                    checker.verify_ipa(self.ipa, self.root)

    def test_rejects_non_executable_main_binary(self):
        self.rows[2] = (checker.APP + 'Mural', self.binary, stat.S_IFREG | 0o644)
        self.write_package(self.rows)
        with self.assertRaisesRegex(ValueError, 'permission'):
            checker.verify_ipa(self.ipa, self.root)

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires macOS ditto and system zip')
    def test_accepts_real_macos_packaging_tools(self):
        staging = self.root / 'staging'
        (staging / 'Payload').mkdir(parents=True)
        subprocess.run(['/usr/bin/ditto', self.app, staging / 'Payload/Mural.app'], check=True)
        subprocess.run(['/usr/bin/zip', '-qry', self.ipa, 'Payload'], cwd=staging, check=True)
        checker.verify_ipa(self.ipa, self.root)


if __name__ == '__main__':
    unittest.main()
