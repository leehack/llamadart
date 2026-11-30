"""Verify the Google Tensor dispatch and notices in an ordinary arm64 APK."""

import argparse
import hashlib
import struct
from pathlib import Path
from zipfile import ZipFile


DISPATCH = 'lib/arm64-v8a/libLiteRtDispatch_GoogleTensor.so'
NOTICES = 'assets/llamadart_notices/google_tensor/'
EXPECTED = {
    DISPATCH: (594728, 'c46a85d4362d77d1ce81eec8d990a2597372a30f874b78b1ad2b2d72d2a4874b'),
    NOTICES + 'LICENSE': (13575, '71c6915d04265772a0339bed47276942c678b45cc01534210ebe6984fd1aec65'),
    NOTICES + 'THIRD_PARTY_NOTICE.txt': (
        148308, 'e1a57d3c031a43f9df1381bbb7806053f49b9ff7d770e69287160d77d387809e',
    ),
}


def verify(apk: Path) -> None:
    with ZipFile(apk) as archive:
        names = archive.namelist()
        for name, (size, digest) in EXPECTED.items():
            if names.count(name) != 1:
                raise ValueError(f'Expected one APK entry for {name}')
            contents = archive.read(name)
            if len(contents) != size or hashlib.sha256(contents).hexdigest() != digest:
                raise ValueError(f'Wrong size or checksum for {name}')
        if [name for name in names if 'libLiteRtDispatch_' in name] != [DISPATCH]:
            raise ValueError('Unexpected dispatch library in ordinary APK')
        if any('libLiteRtCompilerPlugin_' in name or '/libedgetpu_' in name for name in names):
            raise ValueError('An excluded compiler or vendor library is packaged')
        elf = archive.read(DISPATCH)
        if elf[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<H', elf, 18)[0] != 183:
            raise ValueError('Tensor dispatch is not an AArch64 ELF')
        phoff = struct.unpack_from('<Q', elf, 32)[0]
        entsize, entries = struct.unpack_from('<HH', elf, 54)
        for index in range(entries):
            kind, _, offset, address, _, _, _, alignment = struct.unpack_from(
                '<IIQQQQQQ', elf, phoff + index * entsize,
            )
            if kind == 1 and (alignment < 16384 or (address - offset) % 16384):
                raise ValueError('Tensor dispatch has a segment incompatible with 16 KiB pages')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    args = parser.parse_args()
    try:
        verify(args.apk)
    except ValueError as error:
        raise SystemExit(str(error)) from error
    print(f'Verified Tensor dispatch and notices in {args.apk} ({args.apk.stat().st_size} bytes)')
