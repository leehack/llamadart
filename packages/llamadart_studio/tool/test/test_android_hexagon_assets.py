import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify_android_hexagon_assets as verifier


OPTIONAL_FASTRPC = """\
  E: application (line=5)
    E: uses-native-library (line=6)
      A: android:name(0x01010003)="libcdsprpc.so" (Raw: "libcdsprpc.so")
      A: android:required(0x0101028e)=(type 0x12)0x0
"""


def hexagon_payloads():
    files = {
        'libllamadart.so': b'primary host bytes',
        'libggml-hexagon.so': b'Hexagon host bytes',
        'HEXAGON-NOTICES.txt': b'Hexagon attribution',
    } | {f'assets/hexagon/libggml-htp-v{version}.so': str(version).encode()
         for version in (73, 75, 79, 81, 85)}
    entries = {
        (f'lib/arm64-v8a/{name}' if name in {'libllamadart.so', 'libggml-hexagon.so'}
         else f'assets/hexagon/{Path(name).name}'): blob
        for name, blob in files.items()
    }
    entries['assets/hexagon/hexagon-assets.json'] = json.dumps({
        'owner_build_identity': ['owner build'],
        'toolchain_image': 'owner image',
        'android_ndk': 'owner ndk',
        'hexagon_sdk': 'owner sdk',
        'files': {name: hashlib.sha256(blob).hexdigest() for name, blob in files.items()},
    }).encode()
    return entries


class AndroidHexagonAssetsTest(unittest.TestCase):
    def setUp(self):
        self.entries = hexagon_payloads()
        self.path = Path(self.enterContext(tempfile.TemporaryDirectory())) / 'test.apk'
        self.manifest = self.enterContext(patch.object(verifier.subprocess, 'check_output'))
        self.manifest.return_value = OPTIONAL_FASTRPC

    def verify(self):
        with ZipFile(self.path, 'w') as archive:
            for name, blob in self.entries.items():
                archive.writestr(name, blob)
        verifier.verify_apk(self.path, Path('aapt2'))

    def test_checks_paired_libraries_dsp_assets_and_optional_fastrpc(self):
        self.verify()

    def test_rejects_stripped_host_libraries(self):
        for library in ('libllamadart.so', 'libggml-hexagon.so'):
            with self.subTest(library=library):
                self.entries = hexagon_payloads()
                self.entries[f'lib/arm64-v8a/{library}'] = b'stripped'
                with self.assertRaisesRegex(ValueError, rf'SHA-256.*{library}'):
                    self.verify()

    def test_rejects_missing_skeleton_and_notices(self):
        for name in ('libggml-htp-v75.so', 'HEXAGON-NOTICES.txt'):
            with self.subTest(name=name):
                self.entries = hexagon_payloads()
                del self.entries[f'assets/hexagon/{name}']
                with self.assertRaisesRegex(ValueError, rf'Missing.*{name}'):
                    self.verify()

    def test_rejects_unlisted_files_and_misplaced_skeletons(self):
        for entry in ('assets/hexagon/libggml-htp-v86.so', 'lib/arm64-v8a/libggml-htp-v75.so'):
            with self.subTest(entry=entry):
                self.entries = hexagon_payloads()
                self.entries[entry] = b'extra'
                with self.assertRaisesRegex(ValueError, 'Unexpected Hexagon payload'):
                    self.verify()

    def test_requires_optional_fastrpc(self):
        for manifest in (
            OPTIONAL_FASTRPC.replace('libcdsprpc.so', 'libOpenCL.so'),
            OPTIONAL_FASTRPC.replace('0x0\n', '0xffffffff\n'),
        ):
            with self.subTest(manifest=manifest):
                self.manifest.return_value = manifest
                with self.assertRaisesRegex(ValueError, 'optional libcdsprpc.so'):
                    self.verify()


if __name__ == '__main__':
    unittest.main()
