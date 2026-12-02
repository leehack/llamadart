import hashlib
import io
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_android_npu_bundle as verifier
from test_android_hexagon_assets import OPTIONAL_FASTRPC, hexagon_payloads


def arm64_elf(alignment=16384):
    elf = bytearray(120)
    elf[:6] = b'\x7fELF\x02\x01'
    struct.pack_into('<H', elf, 18, 183)
    struct.pack_into('<Q', elf, 32, 64)
    struct.pack_into('<HH', elf, 54, 56, 1)
    struct.pack_into('<IIQQQQQQ', elf, 64, 1, 5, 0, 0, 0, 120, 120, alignment)
    return bytes(elf)


def apk(entries):
    with io.BytesIO() as buf:
        with ZipFile(buf, 'w') as archive:
            for name, body in entries:
                archive.writestr(name, body)
        return buf.getvalue()


class AndroidNpuBundleTest(unittest.TestCase):
    dispatch = 'lib/arm64-v8a/libLiteRtDispatch_MediaTek.so'
    license = verifier.MEDIA_DIR + 'LICENSE'
    module = verifier.MEDIATEK

    def setUp(self):
        self.contents = [(self.dispatch, arm64_elf()), (self.license, b'license')]
        pins = {
            name: (len(blob), hashlib.sha256(blob).hexdigest()) for name, blob in self.contents
        }
        self.enterContext(patch.object(verifier, 'EXPECTED', {self.module: pins}))
        self.directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.manifest = self.enterContext(patch.object(verifier.subprocess, 'check_output'))
        self.manifest.return_value = (
            '  A: android:extractNativeLibs(0x010104ea)=true\n' + OPTIONAL_FASTRPC
        )

    def verify_set(self, *, base=(), split=None):
        output = self.directory / 'test.apks'
        with ZipFile(output, 'w') as archive:
            if base is None:
                hexagon = {}
            else:
                hexagon = hexagon_payloads()
            assets = [(name, data) for name, data in hexagon.items() if name.startswith('assets/')]
            libraries = [(name, data) for name, data in hexagon.items() if name.startswith('lib/')]
            archive.writestr('splits/base-master.apk', apk([*assets, *(base or ())]))
            archive.writestr('splits/base-arm64_v8a.apk', apk(libraries))
            if split is not None:
                archive.writestr(f'splits/{self.module}-master.apk', apk(split))
        verifier.verify_apks(output, Path('aapt2'), {self.module})

    def test_checks_base_manifest_and_vendor_payload(self):
        self.verify_set(split=self.contents)
        self.manifest.return_value = '  A: android:extractNativeLibs(0x010104ea)=false\n'
        with self.assertRaisesRegex(ValueError, 'enable extractNativeLibs'):
            self.verify_set(split=self.contents)

    def test_rejects_dispatcher_in_base(self):
        with self.assertRaisesRegex(ValueError, 'Unexpected payload in base'):
            self.verify_set(base=self.contents[:1], split=self.contents)

    def test_rejects_missing_hexagon_base_payload(self):
        with self.assertRaisesRegex(ValueError, 'Missing.*hexagon-assets.json'):
            self.verify_set(base=None, split=self.contents)

    def test_rejects_hexagon_in_vendor_split(self):
        with self.assertRaisesRegex(ValueError, 'Unexpected Hexagon payload'):
            self.verify_set(split=[*self.contents, ('assets/hexagon/HEXAGON-NOTICES.txt', b'extra')])

    def test_rejects_second_vendor_and_compiler_plugin(self):
        for name, diagnostic in (
            ('libLiteRtDispatch_GoogleTensor.so', 'Unexpected payload'),
            ('libLiteRtCompilerPlugin_mediatek.so', 'Excluded native library'),
        ):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, diagnostic):
                self.verify_set(split=[*self.contents, ('lib/arm64-v8a/' + name, b'other')])

    def test_rejects_missing_or_modified_notices(self):
        with self.assertRaisesRegex(ValueError, 'Missing payload'):
            self.verify_set(split=self.contents[:1])
        with self.assertRaisesRegex(ValueError, 'Wrong size or checksum'):
            self.verify_set(split=[self.contents[0], (self.license, b'License')])

    def test_rejects_non_16k_elf_even_if_pinned(self):
        actual = arm64_elf(4096)
        verifier.EXPECTED[self.module][self.dispatch] = (
            len(actual), hashlib.sha256(actual).hexdigest(),
        )
        with self.assertRaisesRegex(ValueError, '16 KiB'):
            self.verify_set(split=[(self.dispatch, actual), self.contents[1]])


if __name__ == '__main__':
    unittest.main()
