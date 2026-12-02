"""Verify the paired Hexagon host libraries and DSP assets in a Studio arm64 APK."""

import argparse
import hashlib
import json
import re
import subprocess
from pathlib import Path
from zipfile import BadZipFile, ZipFile


ASSET_DIR = 'assets/hexagon/'
MANIFEST = ASSET_DIR + 'hexagon-assets.json'
NOTICES = 'HEXAGON-NOTICES.txt'
NATIVE_DIR = 'lib/arm64-v8a/'
PRIMARY = 'libllamadart.so'
MODULE = 'libggml-hexagon.so'
FASTRPC = 'libcdsprpc.so'
SKELETON = re.compile(r'libggml-htp-v[0-9]+\.so', re.I)


def is_hexagon_payload(name: str) -> bool:
    basename = name.rsplit('/', 1)[-1]
    return (
        name.startswith(ASSET_DIR)
        or basename in {MODULE, NOTICES, 'hexagon-assets.json', FASTRPC}
        or SKELETON.fullmatch(basename) is not None
    )


def _archive_path(name: str) -> str:
    if name in {PRIMARY, MODULE}:
        return NATIVE_DIR + name
    if name == NOTICES:
        return ASSET_DIR + name
    if name.startswith(ASSET_DIR) and SKELETON.fullmatch(name[len(ASSET_DIR):]):
        return name
    raise ValueError(f'Unexpected Hexagon manifest entry: {name}')


def verify_hexagon_payloads(entries) -> dict[str, str]:
    readers = {}
    for name, read in entries:
        if name != NATIVE_DIR + PRIMARY and not is_hexagon_payload(name):
            continue
        if name in readers:
            raise ValueError(f'Duplicate Hexagon payload: {name}')
        readers[name] = read
    if MANIFEST not in readers:
        raise ValueError(f'Missing Hexagon payload: {MANIFEST}')
    manifest_bytes = readers[MANIFEST]()
    manifest = json.loads(manifest_bytes)
    files = manifest.get('files') if isinstance(manifest, dict) else None
    if not isinstance(files, dict) or not {PRIMARY, MODULE, NOTICES} <= files.keys():
        raise ValueError('Hexagon manifest must list both host libraries and the notices')
    if not any(name.startswith(ASSET_DIR) for name in files):
        raise ValueError('Hexagon manifest must list DSP skeletons')
    expected = {_archive_path(name): digest for name, digest in files.items()}
    for name in sorted(expected.keys() - readers.keys()):
        raise ValueError(f'Missing Hexagon payload: {name}')
    for name in sorted(readers.keys() - expected.keys() - {MANIFEST}):
        raise ValueError(f'Unexpected Hexagon payload: {name}')
    observed = {MANIFEST: hashlib.sha256(manifest_bytes).hexdigest()}
    for name, digest in expected.items():
        actual = hashlib.sha256(readers[name]()).hexdigest()
        if actual != digest:
            raise ValueError(f'SHA-256 mismatch for Hexagon payload: {name}')
        observed[name] = actual
    return observed


def verify_apk_fastrpc(manifest: str) -> None:
    library_blocks = re.finditer(
        r'^[ \t]*E: uses-native-library\b[^\n]*\n((?:[ \t]+A:[^\n]*(?:\n|$))*)',
        manifest,
        re.M,
    )
    declarations = [
        match[1] for match in library_blocks
        if re.search(r'android:name(?:\(0x[0-9a-f]+\))?\s*=\s*"libcdsprpc\.so"', match[1])
    ]
    if len(declarations) != 1 or not re.search(
        r'android:required(?:\(0x[0-9a-f]+\))?\s*=\s*(?:\(type 0x12\))?(?:0x0|false)\s*$',
        declarations[0],
        re.M,
    ):
        raise ValueError('APK manifest must declare optional libcdsprpc.so')


def verify_apk(apk: Path, aapt2: Path) -> dict[str, str]:
    with ZipFile(apk) as archive:
        digests = verify_hexagon_payloads(
            (entry.filename, lambda entry=entry: archive.read(entry))
            for entry in archive.infolist() if not entry.is_dir()
        )
    manifest = subprocess.check_output(
        [str(aapt2), 'dump', 'xmltree', str(apk), '--file', 'AndroidManifest.xml'],
        text=True,
    )
    verify_apk_fastrpc(manifest)
    return digests


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    parser.add_argument('--aapt2', type=Path, required=True)
    args = parser.parse_args()
    try:
        digests = verify_apk(args.apk, args.aapt2)
    except (ValueError, OSError, BadZipFile, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
    print('Verified Studio Hexagon APK payload and optional FastRPC declaration')
    for name, digest in sorted(digests.items()):
        print(f'{digest}  {name}')


if __name__ == '__main__':
    main()
