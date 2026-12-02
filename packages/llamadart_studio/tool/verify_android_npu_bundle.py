"""Verify Studio's NPU payloads in an AAB and a bundletool APK set."""

import argparse
import hashlib
import io
import json
import re
import struct
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from zipfile import BadZipFile, ZipFile

from verify_android_hexagon_assets import (
    FASTRPC, is_hexagon_payload, verify_apk_fastrpc, verify_hexagon_payloads,
)
from verify_android_tensor_dispatch import EXPECTED as TENSOR_EXPECTED


TENSOR = 'google_tensor_runtime'
MEDIATEK = 'mediatek_runtime_common'
MEDIA_DIR = 'assets/llamadart_notices/mediatek/'
EXPECTED = {
    TENSOR: TENSOR_EXPECTED,
    MEDIATEK: {
        'lib/arm64-v8a/libLiteRtDispatch_MediaTek.so': (
            183200, '646334f5fba55f5bb61f3da5176cf2d48f1d69f316b228b4e63399c9d52a99d2',
        ),
        MEDIA_DIR + 'LICENSE': (
            13575, '71c6915d04265772a0339bed47276942c678b45cc01534210ebe6984fd1aec65',
        ),
        MEDIA_DIR + 'THIRD_PARTY_NOTICE.txt': (
            156299, 'edfcb51d9b2f67ec06542502e1ad0fceed3d106a274c4fc3105624e41a51a841',
        ),
    },
}
GROUPS = {'Google_Tensor_G6': {TENSOR}, 'Mediatek_MT6989': {MEDIATEK}, 'other': set()}
DIST = '{http://schemas.android.com/apk/distribution}'
ANDROID = '{http://schemas.android.com/apk/res/android}'
EXCLUDED_NATIVE = (
    'libLiteRtCompilerPlugin', 'libedgetpu_', 'libneuron', 'libLlamadartVendor_', 'libQnn',
)


def verify_elf(elf: bytes) -> None:
    if len(elf) < 64 or elf[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<H', elf, 18)[0] != 183:
        raise ValueError('Dispatcher is not an AArch64 ELF')
    phoff = struct.unpack_from('<Q', elf, 32)[0]
    entsize, count = struct.unpack_from('<HH', elf, 54)
    if entsize != 56 or phoff < 64 or phoff + count * entsize > len(elf):
        raise ValueError('Invalid dispatcher program headers')
    load_segments = 0
    for index in range(count):
        kind, _, offset, address, _, _, _, alignment = struct.unpack_from(
            '<IIQQQQQQ', elf, phoff + index * entsize,
        )
        if kind == 1:
            load_segments += 1
            if alignment < 16384 or (address - offset) % 16384:
                raise ValueError('Dispatcher has a segment incompatible with 16 KiB pages')
    if not load_segments:
        raise ValueError('Dispatcher has no load segments')


def verify_payloads(contents: dict, expected_modules: set) -> None:
    for module, entries in contents.items():
        expected = EXPECTED[module] if module in expected_modules else {}
        observed = {}
        for name, read in entries:
            filename = name.rsplit('/', 1)[-1]
            if filename.startswith(EXCLUDED_NATIVE):
                raise ValueError(f'Excluded native library in {module}: {name}')
            if module != 'base' and is_hexagon_payload(name):
                raise ValueError(f'Unexpected Hexagon payload in {module}: {name}')
            if 'libLiteRtDispatch_' not in filename and not name.startswith('assets/llamadart_notices/'):
                continue
            if name in observed or name not in expected:
                raise ValueError(f'Unexpected payload in {module}: {name}')
            observed[name] = read()
        if observed.keys() != expected.keys():
            raise ValueError(f'Missing payload in {module}: {sorted(expected.keys() - observed.keys())}')
        for name, blob in observed.items():
            size, digest = expected[name]
            if len(blob) != size or hashlib.sha256(blob).hexdigest() != digest:
                raise ValueError(f'Wrong size or checksum in {module}: {name}')
            if name.startswith('lib/'):
                verify_elf(blob)
    if 'base' not in contents or not expected_modules <= contents.keys():
        raise ValueError('Bundle is missing a required module')
    verify_hexagon_payloads(contents['base'])


def verify_aab(bundle: Path, bundletool: list[str]) -> None:
    with ZipFile(bundle) as archive:
        contents = {}
        for entry in archive.infolist():
            module, _, name = entry.filename.partition('/')
            if not entry.is_dir() and name.startswith(('lib/', 'assets/')):
                contents.setdefault(module, []).append((name, lambda entry=entry: archive.read(entry)))
        verify_payloads(contents, set(EXPECTED))

    for module, expected_group, min_sdk in (
        ('base', None, None), (TENSOR, 'Google_Tensor_G6', '37'), (MEDIATEK, 'Mediatek_MT6989', '31'),
    ):
        manifest = ET.fromstring(subprocess.check_output(
            [*bundletool, 'dump', 'manifest', f'--bundle={bundle}', f'--module={module}'],
        ))
        application = manifest.find('application')
        if module == 'base':
            if application is None or application.get(ANDROID + 'extractNativeLibs') != 'true':
                raise ValueError('AAB base manifest must enable extractNativeLibs')
            fastrpc = [
                node for node in application.findall('uses-native-library')
                if node.get(ANDROID + 'name') == FASTRPC
            ]
            if len(fastrpc) != 1 or fastrpc[0].get(ANDROID + 'required') != 'false':
                raise ValueError('AAB base manifest must declare optional libcdsprpc.so')
            continue
        config = manifest.find(f'{DIST}module')
        install = config.find(f'{DIST}delivery/{DIST}install-time') if config is not None else None
        groups = [] if install is None else install.findall(
            f'{DIST}conditions/{DIST}device-groups/{DIST}device-group',
        )
        minimum = None if install is None else install.find(f'{DIST}conditions/{DIST}min-sdk')
        removable = None if install is None else install.find(f'{DIST}removable')
        fusing = None if config is None else config.find(f'{DIST}fusing')
        if (
            [group.get(DIST + 'name') for group in groups] != [expected_group]
            or minimum is None or minimum.get(DIST + 'value') != min_sdk
            or removable is None or removable.get(DIST + 'value') != 'true'
            or fusing is None or fusing.get(DIST + 'include') != 'false'
            or application is None or application.get(ANDROID + 'hasCode') != 'false'
        ):
            raise ValueError(f'Wrong install-time conditions for {module}')


def verify_apks(apks: Path, aapt2: Path, expected_modules: set) -> None:
    with ZipFile(apks) as archive, tempfile.TemporaryDirectory() as scratch:
        contents = {}
        archives = []
        found_base = False
        try:
            for entry in archive.infolist():
                if not entry.filename.endswith('.apk'):
                    continue
                name = Path(entry.filename).stem
                module, _, _ = name.partition('-')
                if entry.filename != f'splits/{name}.apk' or module not in {'base', *expected_modules}:
                    raise ValueError(f'Unexpected APK in device APK set: {entry.filename}')
                apk_bytes = archive.read(entry)
                if name == 'base-master':
                    if found_base:
                        raise ValueError('Duplicate APK base manifest')
                    found_base = True
                    apk_path = Path(scratch) / 'base.apk'
                    apk_path.write_bytes(apk_bytes)
                    manifest = subprocess.check_output(
                        [str(aapt2), 'dump', 'xmltree', str(apk_path), '--file', 'AndroidManifest.xml'],
                        text=True,
                    )
                    if not re.search(r'extractNativeLibs(?:\(0x[0-9a-f]+\))?\s*=\s*(?:\(type 0x12\))?(?:0xffffffff|true)\s*$', manifest, re.M):
                        raise ValueError('APK base manifest must enable extractNativeLibs')
                    verify_apk_fastrpc(manifest)
                apk = ZipFile(io.BytesIO(apk_bytes))
                archives.append(apk)
                entries = contents.setdefault(module, [])
                for source in apk.infolist():
                    if not source.is_dir():
                        entries.append(
                            (source.filename, lambda apk=apk, source=source: apk.read(source)),
                        )
            if not found_base:
                raise ValueError('Device APK set is missing base-master.apk')
            verify_payloads(contents, expected_modules)
        finally:
            for apk in archives:
                apk.close()


def verify_selection(apks: Path, bundletool: list[str], spec: Path, group: str) -> None:
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch)
        target = json.loads(spec.read_text())
        target['deviceGroups'] = [group]
        selected_spec = root / 'spec.json'
        selected_spec.write_text(json.dumps(target))
        output = root / 'selected'
        output.mkdir()
        subprocess.run(
            [*bundletool, 'extract-apks', f'--apks={apks}', f'--device-spec={selected_spec}',
             f'--output-dir={output}'],
            check=True, capture_output=True,
        )
        modules = {apk.stem.partition('-')[0] for apk in output.glob('*.apk')}
        if modules != {'base', *GROUPS[group]} or not (output / 'base-master.apk').exists():
            raise ValueError(f'Wrong APK selection for {group}: {sorted(modules)}')


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, required=True)
    parser.add_argument('--bundletool', type=Path, required=True)
    parser.add_argument('--apks', type=Path, required=True)
    parser.add_argument('--aapt2', type=Path, required=True)
    parser.add_argument('--device-spec', type=Path, required=True)
    parser.add_argument('--device-group', choices=GROUPS, required=True)
    args = parser.parse_args()
    try:
        bundletool = ['java', '-jar', str(args.bundletool)]
        verify_aab(args.bundle, bundletool)
        verify_apks(args.apks, args.aapt2, set(EXPECTED))
        verify_selection(args.apks, bundletool, args.device_spec, args.device_group)
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.stderr.decode() if error.stderr else str(error)) from error
    except (ValueError, BadZipFile, ET.ParseError) as error:
        raise SystemExit(str(error)) from error
    print(f'Verified Studio NPU payloads and selection for {args.device_group}')


if __name__ == '__main__':
    main()
