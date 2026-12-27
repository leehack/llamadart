"""Match the SD 1.5 checkpoint's headers to the directory layout."""

import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys


VAE_ATTENTION_WEIGHTS = {
    f'first_stage_model.{side}.mid.attn_1.{projection}.weight'
    for side in ('encoder', 'decoder')
    for projection in ('q', 'k', 'v', 'proj_out')
}


def main(source: Path, output: Path) -> None:
    if output.exists():
        raise FileExistsError('The layout control needs a fresh destination')

    with source.open('rb') as checkpoint:
        prefix = checkpoint.read(8)
        header_size, = struct.unpack('<Q', prefix)
        if not 0 < header_size <= 16 * (1 << 20):
            raise ValueError('Invalid Safetensors header size')
        header = checkpoint.read(header_size)
    old, new = b'"alphas_cumprod":', b'"alphas_ignored":'
    if len(header) != header_size or header.count(old) != 1 or new in header:
        raise ValueError('Unexpected SD 1.5 checkpoint schedule header')

    tensors = json.loads(header.replace(old, new))
    attention_weights = {
        name for name, tensor in tensors.items()
        if name.startswith('first_stage_model.') and '.mid.attn_1.' in name
        and name.endswith('.weight') and len(tensor['shape']) == 4
    }
    if attention_weights != VAE_ATTENTION_WEIGHTS:
        raise ValueError('Expected eight SD 1.5 VAE attention weights')
    for name in attention_weights:
        tensor = tensors[name]
        if tensor['shape'] != [512, 512, 1, 1] or tensor['dtype'] != 'F32':
            raise ValueError('Unexpected SD 1.5 VAE attention weight layout')
        tensor['shape'] = [512, 512]

    updated = json.dumps(tensors, separators=(',', ':')).encode('utf-8')
    if len(updated) > header_size:
        raise ValueError('The layout control header needs more space')
    if sys.platform != 'darwin' or subprocess.run(
        ['cp', '-c', source, output], capture_output=True, check=False
    ).returncode != 0:
        shutil.copyfile(source, output)

    with output.open('r+b') as checkpoint:
        checkpoint.seek(len(prefix))
        # Keep the header length fixed so the tensor data starts at the same byte.
        checkpoint.write(updated.ljust(header_size))


if __name__ == '__main__':
    main(*map(Path, sys.argv[1:]))
