"""Copy the SD 1.5 control, retaining tensor bytes and shifting no offsets."""

from pathlib import Path
import shutil
import struct
import subprocess
import sys


def main(source: Path, output: Path) -> None:
    if output.exists():
        raise FileExistsError('The schedule control needs a fresh destination')
    if sys.platform != 'darwin' or subprocess.run(
        ['cp', '-c', source, output], capture_output=True, check=False
    ).returncode != 0:
        shutil.copyfile(source, output)

    with output.open('r+b') as checkpoint:
        prefix = checkpoint.read(8)
        header_size = struct.unpack('<Q', prefix)[0]
        if not 0 < header_size <= 16 * (1 << 20):
            raise ValueError('Invalid Safetensors header size')
        header = checkpoint.read(header_size)
        old, new = b'"alphas_cumprod":', b'"alphas_ignored":'
        if len(header) != header_size or header.count(old) != 1 or new in header:
            raise ValueError('Unexpected SD 1.5 checkpoint schedule header')
        checkpoint.seek(len(prefix) + header.index(old))
        checkpoint.write(new)


if __name__ == '__main__':
    main(*map(Path, sys.argv[1:]))
